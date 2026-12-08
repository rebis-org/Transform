import CQuickJS
import Foundation
import ModsABI

enum QjsFault: Error, Equatable, Sendable {
    case exception(String)
    case oom
    case interrupted
}

final class QjsEngine {
    let runtime: OpaquePointer
    let context: OpaquePointer

    private var handlers: ContiguousArray<([String]) -> String> = []
    private(set) var interrupted = false
    private var call: ModsCall?
    private var deadline = TimeInterval.infinity
    private var cpuDeadline = TimeInterval.infinity

    init?(memoryLimitBytes: Int) {
        guard let runtime = JS_NewRuntime() else { return nil }

        JS_SetMaxStackSize(runtime, 6 << 20)
        guard let context = JS_NewContext(runtime) else {
            JS_FreeRuntime(runtime)
            return nil
        }

        self.runtime = runtime
        self.context = context
        JS_SetMemoryLimit(runtime, memoryLimitBytes)
        JS_SetContextOpaque(context, Unmanaged.passUnretained(self).toOpaque())
        JS_SetInterruptHandler(runtime, { context, _ in
            guard let context, let opaque = JS_GetContextOpaque(context) else { return 0 }

            let owner = Unmanaged<QjsEngine>.fromOpaque(opaque).takeUnretainedValue()
            if owner.shouldInterrupt {
                owner.interrupted = true
                return 1
            }
            return 0
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        JS_FreeContext(context)
        JS_FreeRuntime(runtime)
    }

    func begin(call: ModsCall, cpuMilliseconds: Int) {
        self.call = call
        interrupted = false
        deadline = call.deadline
        cpuDeadline = threadCPUTime() + TimeInterval(cpuMilliseconds) / 1_000
    }

    func callFunction(_ name: String, _ arguments: [String]) throws(QjsFault) -> String {
        JS_UpdateStackTop(runtime)
        let function = name.withCString { qjs_get_global(context, $0) }
        defer { qjs_free_value(context, function) }
        if qjs_is_exception(function) { throw takeFault() }
        guard qjs_is_function(context, function) else {
            throw .exception("\(name) is not a function")
        }

        let values = arguments.map(stringValue)
        defer { for value in values { qjs_free_value(context, value) } }
        let result = values.withUnsafeBufferPointer { buffer in
            qjs_call(context, function, buffer.baseAddress, Int32(buffer.count))
        }
        return try finish(result)
    }

    func evaluate(_ code: String, filename: String) throws(QjsFault) -> String {
        JS_UpdateStackTop(runtime)
        let value = filename.withCString { filenamePointer in
            code.withCString { codePointer in
                qjs_eval(context, codePointer, code.utf8.count, filenamePointer)
            }
        }
        return try finish(value)
    }

    func registerFunction(_ name: String, _ handler: @escaping ([String]) -> String) throws(QjsFault) {
        let magic = Int32(handlers.count)
        handlers.append(handler)
        let defined = name.withCString { pointer in
            qjs_define_function(context, pointer, quickJSTrampoline, 2, magic)
        }
        if !defined {
            throw takeFault()
        }
    }

    fileprivate func hostValue(_ string: String) -> JSValue {
        qjs_to_jsvalue(stringValue(string))
    }

    fileprivate func invoke(magic: Int32, arguments: [String]) -> String {
        guard magic >= 0, Int(magic) < handlers.count else { return "" }

        return handlers[Int(magic)](arguments)
    }

    fileprivate func text(_ value: QjsValue) -> String? {
        var length = 0
        guard let pointer = qjs_to_cstring(context, value, &length) else {
            return nil
        }

        defer { qjs_free_cstring(context, pointer) }
        return Self.decode(pointer, count: length)
    }

    private var shouldInterrupt: Bool {
        if call?.isTripped == true { return true }
        if ProcessInfo.processInfo.systemUptime > deadline { return true }

        return cpuDeadline != .infinity && threadCPUTime() > cpuDeadline
    }

    private func finish(_ value: QjsValue) throws(QjsFault) -> String {
        defer { qjs_free_value(context, value) }
        if qjs_is_exception(value) { throw takeFault() }
        guard qjs_is_string(value) else { return "" }

        var length = 0
        guard let pointer = qjs_to_cstring(context, value, &length) else {
            qjs_clear_exception(context)
            throw .oom
        }

        defer { qjs_free_cstring(context, pointer) }
        return Self.decode(pointer, count: length)
    }

    private func stringValue(_ text: String) -> QjsValue {
        if #available(macOS 26.0, *) {
            return text.utf8Span.span.withUnsafeBufferPointer { buffer in
                qjs_new_string(context, buffer.baseAddress, buffer.count)
            }
        }
        if let value = text.utf8.withContiguousStorageIfAvailable({ buffer in
            qjs_new_string(context, buffer.baseAddress, buffer.count)
        }) {
            return value
        }
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { buffer in
            qjs_new_string(context, buffer.baseAddress, buffer.count)
        }
    }

    private func takeFault() -> QjsFault {
        if interrupted {
            qjs_clear_exception(context)
            return .interrupted
        }

        var code: Int32 = 0
        let pointer = qjs_take_exception(context, &code)
        defer { if let pointer { free(pointer) } }
        if Int(code) == QJS_FAULT_OOM { return .oom }

        return .exception(pointer.map { String(cString: $0) } ?? "unknown error")
    }

    private static func decode(_ pointer: UnsafePointer<CChar>, count: Int) -> String {
        let bytes = UnsafeRawBufferPointer(start: pointer, count: count)
        if #available(macOS 26.0, *),
           let span = try? UTF8Span(validating: unsafe Span<UInt8>(_unsafeBytes: bytes)) {
            return String(copying: span)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private func formatNumber(_ number: Double) -> String {
    Int64(exactly: number).map(String.init) ?? String(number)
}

private func quickJSTrampoline(
    _ context: OpaquePointer?,
    _: JSValue,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<JSValue>?,
    _ magic: Int32,
) -> JSValue {
    guard let context, let argv, let opaque = JS_GetContextOpaque(context) else {
        return qjs_to_jsvalue(qjs_undefined())
    }

    let owner = Unmanaged<QjsEngine>.fromOpaque(opaque).takeUnretainedValue()
    var arguments: [String] = []
    arguments.reserveCapacity(Int(argc))
    for index in 0 ..< Int(argc) {
        let value = unsafe qjs_from_jsvalue(argv[index])
        if qjs_is_string(value) {
            guard let text = owner.text(value) else {
                qjs_clear_exception(context)
                return qjs_throw_oom(context)
            }

            arguments.append(text)
        } else {
            var number = 0.0
            arguments.append(
                qjs_to_double(context, value, &number) ? formatNumber(number) : "",
            )
        }
    }
    return owner.hostValue(owner.invoke(magic: magic, arguments: arguments))
}

func threadCPUTime() -> TimeInterval {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9
}
