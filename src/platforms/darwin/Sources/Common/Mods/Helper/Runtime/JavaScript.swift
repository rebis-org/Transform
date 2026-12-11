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
        guard let text = text(value) else {
            qjs_clear_exception(context)
            throw .oom
        }

        return text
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

func threadCPUTime() -> TimeInterval {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9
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

enum JavaScript {
    static func make(limits: ModsLimits, hostCall: @escaping Guest.HostCall) -> Guest {
        let state = JavaScriptState(limits: limits, hostCall: hostCall)
        return Guest(
            kind: .javaScript,
            load: { data, entry, call in state.load(data, entry: entry, call: call) },
            call: { capability, version, method, payload, call in
                state.call(capability, version, method, payload, call: call)
            },
            dispose: { state.dispose() },
            takeOrigin: state.takeFaultOrigin,
        )
    }

    static func integer(_ value: String?) -> Int64 {
        guard let value, let number = Int64(value) else { return 0 }

        return number
    }

    static func log(_ arguments: borrowing [String], hostCall: Guest.HostCall) {
        guard arguments.count >= 2 else { return }

        let level = String(arguments[0].prefix(16))
        let message = String(arguments[1].prefix(2_048))
        let payload = ModsJSON.object([
            "level": .string(level),
            "message": .string(message),
        ])
        if case let .status(status, _) = hostCall("log", "write", payload), status == .unavailable {
            let line = "[\(level)] \(message)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    static func archiveJSON(_ method: String, _ payload: ModsJSON?, hostCall: Guest.HostCall) -> String {
        envelope(hostCall("archive", method, payload))
    }

    static func archiveRead(_ arguments: [String], hostCall: Guest.HostCall) -> String {
        let payload = ModsJSON.object([
            "ordinal": .integer(integer(arguments.first)),
            "offset": .integer(integer(arguments.dropFirst().first)),
            "length": .integer(integer(arguments.dropFirst(2).first)),
        ])
        switch hostCall("archive", "read", payload) {
        case let .value(value):
            guard let data = value["data"]?.stringValue else {
                return errorEnvelope("The archive read returned no data.")
            }

            return okEnvelope(.string(data))

        case let .status(_, diagnostic):
            return errorEnvelope(diagnostic)
        }
    }

    static func emitString(_ tree: ModsJSON) -> String {
        String(bytes: ModsCodec.emit(tree), encoding: .utf8) ?? ""
    }

    static func faultOrigin(_ fault: QjsFault, source: String) -> ModsOrigin? {
        guard case let .exception(description) = fault else { return nil }

        var cursor = description.startIndex
        while let range = description.range(of: source + ":", range: cursor ..< description.endIndex) {
            if let origin = position(description, from: range.upperBound, source: source) {
                return origin
            }
            cursor = range.upperBound
        }
        return nil
    }

    static func faultOutcome(_ fault: QjsFault) -> ModsOutcome<ModsJSON> {
        switch fault {
        case let .exception(message):
            .status(.invalidData, message)

        case .oom:
            .status(.resourceLimit, "The JavaScript heap limit was reached.")

        case .interrupted:
            .status(.resourceLimit, "The JavaScript call exceeded its CPU or wall limit.")
        }
    }

    static let prelude = #"""
    "use strict";
    (() => {
      const providers = new Map();
      const answer = (raw) => {
        const envelope = JSON.parse(raw);
        if (!envelope.ok) throw new Error(envelope.message);
        return envelope.value;
      };
      const routes = Object.freeze({
        "rules.list": (provider) => ({ rules: provider.list() }),
        "listing.project": (provider, payload) => ({
          decisions: provider.project(JSON.parse(payload || "{}")),
        }),
        "ui.render": (provider) => ({ nodes: provider.render() }),
        "ui.event": (provider, payload) => {
          const event = JSON.parse(payload || "{}");
          return {
            nodes: provider.event(String(event.action || ""), Boolean(event.isOn)),
          };
        },
      });
      const index = (value, name) => {
        const number = Number(value);
        if (!Number.isInteger(number) || number < 0) throw new Error("invalid " + name);
        return number;
      };
      const transform = {
        provide(capability, version, implementation) {
          if (typeof capability !== "string" || typeof version !== "number" || implementation == null) {
            throw new Error("invalid provider");
          }
          providers.set(capability + "@" + version, implementation);
        },
        log(level, message) {
          __transform_log(String(level), String(message));
        },
        archive: {
          info() {
            return answer(__transform_archive_info());
          },
          entry(ordinal) {
            return answer(__transform_archive_entry(String(index(ordinal, "ordinal"))));
          },
          read(ordinal, offset, length) {
            return answer(__transform_archive_read(
              String(index(ordinal, "ordinal")),
              String(index(offset, "offset")),
              String(index(length, "length")),
            ));
          },
        },
      };
      Object.freeze(transform);
      Object.freeze(transform.archive);
      globalThis.Transform = transform;
      globalThis.__transform_dispatch = (capability, version, method, payload) => {
        const provider = providers.get(capability + "@" + version);
        if (!provider) throw new Error("no provider for " + capability);
        const route = routes[capability + "." + method];
        if (!route) throw new Error("no method " + method);
        return JSON.stringify(route(provider, payload));
      };
    })();
    """#

    private static func envelope(_ outcome: ModsOutcome<ModsJSON>) -> String {
        switch outcome {
        case let .value(value):
            okEnvelope(value)

        case let .status(_, diagnostic):
            errorEnvelope(diagnostic)
        }
    }

    private static func okEnvelope(_ value: ModsJSON) -> String {
        emitString(.object(["ok": .bool(true), "value": value]))
    }

    private static func errorEnvelope(_ message: String) -> String {
        emitString(.object(["ok": .bool(false), "message": .string(message)]))
    }

    private static func position(_ text: String, from index: String.Index, source: String) -> ModsOrigin? {
        var cursor = index

        func number() -> Int? {
            let start = cursor
            while cursor < text.endIndex, text[cursor].isASCII, text[cursor].isNumber {
                cursor = text.index(after: cursor)
            }
            guard cursor > start else { return nil }

            return Int(text[start ..< cursor])
        }

        guard let line = number(), cursor < text.endIndex, text[cursor] == ":" else { return nil }

        cursor = text.index(after: cursor)
        guard let column = number() else { return nil }

        return ModsOrigin(source: source, line: line, column: column)
    }
}

private final class JavaScriptState {
    private struct Spend {
        let moment: TimeInterval
        let cpuSeconds: Double
    }

    private let limits: ModsLimits
    private let hostCall: Guest.HostCall
    private var engine: QjsEngine?
    private var faultOrigin: ModsOrigin?
    private var installed = false
    private var sourceName = "mod.js"
    private var spend: [Spend] = []

    init(limits: ModsLimits, hostCall: @escaping Guest.HostCall) {
        self.limits = limits
        self.hostCall = hostCall
    }

    func call(
        _ capability: String,
        _ version: Int,
        _ method: String,
        _ payload: ModsJSON?,
        call: ModsCall,
    ) -> ModsOutcome<ModsJSON> {
        guard let engine else {
            return .status(.unavailable, "The JavaScript context is disposed.")
        }
        guard let started = begin(engine, call) else {
            return .status(.resourceLimit, "The JavaScript CPU quota for the window is spent.")
        }

        defer { finishQuota(started) }
        do {
            let text = try engine.callFunction("__transform_dispatch", [
                capability, String(version), method, JavaScript.emitString(payload ?? .object([:])),
            ])
            if engine.interrupted { return JavaScript.faultOutcome(.interrupted) }
            let tree: ModsJSON? = if #available(macOS 26.0, *) {
                ModsCodec.parse(text.utf8Span.span)
            } else {
                ModsCodec.parse(Array(text.utf8))
            }
            guard let tree else {
                return .status(.invalidData, "The dispatcher returned invalid JSON.")
            }

            return .value(tree)
        } catch {
            faultOrigin = JavaScript.faultOrigin(error, source: sourceName)
            return JavaScript.faultOutcome(error)
        }
    }

    func dispose() {
        engine = nil
        installed = false
    }

    func load(_ source: Data, entry: String, call: ModsCall) -> ModsOutcome<ModsJSON> {
        guard source.count <= limits[.sourceBytes] else {
            return .status(.resourceLimit, "The JavaScript source exceeds its limit.")
        }
        guard let text = String(bytes: source, encoding: .utf8) else {
            return .status(.invalidData, "The source is not UTF-8.")
        }

        let qjs: QjsEngine
        if let engine {
            qjs = engine
        } else {
            guard let created = QjsEngine(memoryLimitBytes: limits[.heapBytes]) else {
                return .status(.resourceLimit, "The JavaScript engine could not start.")
            }

            engine = created
            qjs = created
        }

        guard let started = begin(qjs, call) else {
            return .status(.resourceLimit, "The JavaScript CPU quota for the window is spent.")
        }

        defer { finishQuota(started) }

        if !installed {
            do {
                try install(qjs)
                installed = true
            } catch {
                return JavaScript.faultOutcome(error)
            }
        }

        sourceName = entry
        do {
            _ = try qjs.evaluate(text, filename: entry)
            return qjs.interrupted ? JavaScript.faultOutcome(.interrupted) : .value(.null)
        } catch {
            faultOrigin = JavaScript.faultOrigin(error, source: entry)
            return JavaScript.faultOutcome(error)
        }
    }

    func takeFaultOrigin() -> ModsOrigin? {
        defer { faultOrigin = nil }

        return faultOrigin
    }

    private func begin(_ engine: QjsEngine, _ call: ModsCall) -> TimeInterval? {
        let now = ProcessInfo.processInfo.systemUptime
        guard let budget = quotaBudget(now: now) else { return nil }

        let started = threadCPUTime()
        engine.begin(call: call, cpuMilliseconds: Int(budget * 1_000))
        return started
    }

    private func finishQuota(_ started: TimeInterval) {
        spend.append(Spend(
            moment: ProcessInfo.processInfo.systemUptime,
            cpuSeconds: max(0, threadCPUTime() - started),
        ))
    }

    private func install(_ engine: QjsEngine) throws(QjsFault) {
        let hostCall = hostCall
        let functions: [(String, ([String]) -> String)] = [
            ("__transform_log", { arguments in
                JavaScript.log(arguments, hostCall: hostCall)
                return ""
            }),
            ("__transform_archive_info", { _ in JavaScript.archiveJSON("info", nil, hostCall: hostCall) }),
            ("__transform_archive_entry", { arguments in
                JavaScript.archiveJSON("entry", .object(["ordinal": .integer(JavaScript.integer(arguments.first))]), hostCall: hostCall)
            }),
            ("__transform_archive_read", { arguments in JavaScript.archiveRead(arguments, hostCall: hostCall) }),
        ]
        for (name, handler) in functions {
            try engine.registerFunction(name, handler)
        }
        _ = try engine.evaluate(JavaScript.prelude, filename: "transform-prelude.js")
    }

    private func quotaBudget(now: TimeInterval) -> Double? {
        let window = TimeInterval(limits[.quotaWindowMilliseconds]) / 1_000
        spend = spend.filter { now - $0.moment < window }
        let quota = TimeInterval(limits[.quotaCpuMilliseconds]) / 1_000
        let remaining = quota - spend.reduce(0) { $0 + $1.cpuSeconds }
        guard remaining > 0 else { return nil }

        return min(TimeInterval(limits[.callCpuMilliseconds]) / 1_000, remaining)
    }
}
