import Foundation
import Macros
import ModsABI
import ModsSDK
import Synchronization
@_spi(Fuzzing) import WasmKit

enum WasmFault: Error {
    case deadline
    case terminated
    case allocation
}

@MemberwiseInit(access: "fileprivate")
private struct Instantiation {
    let store: Store
    let instance: Instance
    let gate: WasmCallGate
}

@MemberwiseInit(access: "fileprivate")
private final class WasmMemoryLimit: ResourceLimiter, Sendable {
    private let bytes: Int

    func limitMemoryGrowth(to desired: Int) -> Bool {
        desired <= bytes
    }
}

private final class HostcallGate: Sendable {
    private let depth = Mutex(0)

    func enter() -> Bool {
        depth.withLock { depth in
            guard depth == 0 else { return false }

            depth += 1
            return true
        }
    }

    func leave() {
        depth.withLock { $0 -= 1 }
    }
}

private enum WasiPreview1 {
    enum Errno: UInt32 {
        case badf = 8
        case fault = 21
        case notsup = 58
        case notcapable = 76
    }

    enum Behavior {
        case success
        case sizes
        case clockResolution
        case clockTime
        case errno(Errno)
        case random
        case exit
    }

    struct Signature {
        let parameters: [ValueType]
        let results: [ValueType]

        init(_ text: String) {
            var parameters: [ValueType] = []
            var results: [ValueType] = []
            var inResults = false
            for byte in text.utf8 {
                switch byte {
                case 0x3E:
                    inResults = true

                case 0x69:
                    if inResults { results.append(.i32) } else { parameters.append(.i32) }

                case 0x6C:
                    if inResults { results.append(.i64) } else { parameters.append(.i64) }

                default:
                    preconditionFailure("A WASI signature states only i, l, and >.")
                }
            }
            self.parameters = parameters
            self.results = results
        }
    }

    struct Stub {
        let name: String
        let behavior: Behavior
        let signature: Signature

        init(_ name: String, _ behavior: Behavior, _ signature: String) {
            self.name = name
            self.behavior = behavior
            self.signature = Signature(signature)
        }
    }

    private static let clocks: [UInt32: clockid_t] = [
        0: CLOCK_REALTIME,
        1: CLOCK_UPTIME_RAW,
        2: CLOCK_PROCESS_CPUTIME_ID,
        3: CLOCK_THREAD_CPUTIME_ID,
    ]

    static let stubs: [Stub] = [
        .init("args_get", .success, "ii>i"),
        .init("args_sizes_get", .sizes, "ii>i"),
        .init("clock_res_get", .clockResolution, "ii>i"),
        .init("clock_time_get", .clockTime, "ili>i"),
        .init("environ_get", .success, "ii>i"),
        .init("environ_sizes_get", .sizes, "ii>i"),
        .init("fd_advise", .errno(.badf), "illi>i"),
        .init("fd_allocate", .errno(.badf), "ill>i"),
        .init("fd_close", .errno(.badf), "i>i"),
        .init("fd_datasync", .errno(.badf), "i>i"),
        .init("fd_fdstat_get", .errno(.badf), "ii>i"),
        .init("fd_fdstat_set_flags", .errno(.badf), "ii>i"),
        .init("fd_fdstat_set_rights", .errno(.badf), "ill>i"),
        .init("fd_filestat_get", .errno(.badf), "ii>i"),
        .init("fd_filestat_set_size", .errno(.badf), "il>i"),
        .init("fd_filestat_set_times", .errno(.badf), "illi>i"),
        .init("fd_pread", .errno(.badf), "iiili>i"),
        .init("fd_prestat_get", .errno(.badf), "ii>i"),
        .init("fd_prestat_dir_name", .errno(.badf), "iii>i"),
        .init("fd_pwrite", .errno(.badf), "iiili>i"),
        .init("fd_read", .errno(.badf), "iiii>i"),
        .init("fd_readdir", .errno(.badf), "iiili>i"),
        .init("fd_renumber", .errno(.badf), "ii>i"),
        .init("fd_seek", .errno(.badf), "ilii>i"),
        .init("fd_sync", .errno(.badf), "i>i"),
        .init("fd_tell", .errno(.badf), "ii>i"),
        .init("fd_write", .errno(.badf), "iiii>i"),
        .init("path_create_directory", .errno(.notcapable), "iii>i"),
        .init("path_filestat_get", .errno(.notcapable), "iiiii>i"),
        .init("path_filestat_set_times", .errno(.notcapable), "iiiilli>i"),
        .init("path_link", .errno(.notcapable), "iiiiiii>i"),
        .init("path_open", .errno(.notcapable), "iiiiillii>i"),
        .init("path_readlink", .errno(.notcapable), "iiiiii>i"),
        .init("path_remove_directory", .errno(.notcapable), "iii>i"),
        .init("path_rename", .errno(.notcapable), "iiiiii>i"),
        .init("path_symlink", .errno(.notcapable), "iiiii>i"),
        .init("path_unlink_file", .errno(.notcapable), "iii>i"),
        .init("poll_oneoff", .errno(.notsup), "iiii>i"),
        .init("proc_exit", .exit, "i>"),
        .init("random_get", .random, "ii>i"),
        .init("sched_yield", .success, ">i"),
        .init("sock_accept", .errno(.notsup), "iii>i"),
        .init("sock_recv", .errno(.notsup), "iiiiii>i"),
        .init("sock_send", .errno(.notsup), "iiiii>i"),
        .init("sock_shutdown", .errno(.notsup), "ii>i"),
    ]

    static func perform(
        _ behavior: Behavior,
        caller: borrowing Caller,
        arguments: [Value],
    ) throws -> [Value] {
        switch behavior {
        case .success:
            [.i32(0)]

        case .sizes:
            sizes(caller: caller, arguments: arguments)

        case .clockResolution:
            resolution(caller: caller, arguments: arguments)

        case .clockTime:
            time(caller: caller, arguments: arguments)

        case let .errno(value):
            failure(value)

        case .random:
            random(caller: caller, arguments: arguments)

        case .exit:
            throw WasmFault.terminated
        }
    }

    static func failure(_ value: Errno) -> [Value] {
        [.i32(value.rawValue)]
    }

    private static func resolution(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = GuestMemory.memory(in: caller),
              GuestMemory.write(UInt64(1), to: memory, at: arguments[1]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }

    private static func random(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = GuestMemory.memory(in: caller) else {
            return failure(.fault)
        }

        let offset = Int(arguments[0].i32)
        let count = Int(arguments[1].i32)
        return GuestMemory.withSlice(memory) { slice in
            guard slice.contains(offset: offset, length: count) else {
                return failure(.fault)
            }

            var generated = SystemRandomNumberGenerator()
            var cursor = offset
            var remaining = count
            while remaining > 0 {
                var chunk = generated.next()
                let take = min(remaining, MemoryLayout<UInt64>.size)
                let written = withUnsafeBytes(of: &chunk) { raw in
                    slice.write(offset: cursor, bytes: Array(raw.prefix(take)))
                }
                guard written else { return failure(.fault) }

                cursor += take
                remaining -= take
            }
            return [.i32(0)]
        } ?? failure(.fault)
    }

    private static func sizes(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = GuestMemory.memory(in: caller),
              GuestMemory.write(UInt32(0), to: memory, at: arguments[0]),
              GuestMemory.write(UInt32(0), to: memory, at: arguments[1]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }

    private static func time(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        let now = clock_gettime_nsec_np(clocks[arguments[0].i32] ?? CLOCK_UPTIME_RAW)
        guard let memory = GuestMemory.memory(in: caller),
              GuestMemory.write(now, to: memory, at: arguments[2]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }
}

private final class WasmState {
    private let limits: ModsLimits
    private let hostCall: Guest.HostCall
    private var store: Store?
    private var instance: Instance?
    private let hostcallGate = HostcallGate()

    init(limits: ModsLimits, hostCall: @escaping Guest.HostCall) {
        self.limits = limits
        self.hostCall = hostCall
    }

    func call(
        _ capability: String,
        _: Int,
        _ method: String,
        _ payload: ModsJSON?,
        call: ModsCall,
    ) -> ModsOutcome<ModsJSON> {
        guard let instance, let store, let memory = instance.exports[memory: "memory"] else {
            return .status(.invalidData, "The module is not loaded.")
        }
        guard let alloc = instance.exports[function: "transform_alloc"],
              let dispatch = instance.exports[function: "transform_dispatch"] else {
            return .status(.unsupported, "The guest does not export transform_dispatch.")
        }

        let parts = [Array(capability.utf8), Array(method.utf8), payload.map(ModsCodec.emit) ?? Array("{}".utf8)]
        let totalBytes = parts.reduce(0) { $0 + $1.count }
        guard totalBytes <= Int(UInt32.max) else {
            return .status(.resourceLimit, "The call input exceeds guest memory.")
        }

        let gate = WasmCallGate(store: store, call: call)
        let result: [Value]
        do {
            result = try gate.run {
                let base = try alloc([.i32(UInt32(totalBytes))]).first?.i32 ?? 0
                guard base > 0, let spans = GuestMemory.write(parts, to: memory, at: Int(base)) else {
                    throw WasmFault.allocation
                }

                return try dispatch(spans.flatMap(\.arguments))
            }
        } catch WasmFault.deadline {
            return .status(.resourceLimit, "The WebAssembly call exceeded its wall limit.")
        } catch WasmFault.allocation {
            return .status(.resourceLimit, "The guest could not allocate the call input.")
        } catch WasmFault.terminated {
            return .status(.internalFailure, "The guest terminated the call with proc_exit.")
        } catch {
            return .status(.internalFailure, "The guest failed without a typed fault.")
        }
        guard let packed = result.first?.i64 else {
            return .status(.invalidData, "The dispatcher returned no value.")
        }

        let (pointer, length) = PackedPointer.unpack(Int64(bitPattern: packed))
        guard length > 0 else { return .value(.null) }
        guard let tree = ModsCodec.parse(GuestMemory.bytes(memory, Int(pointer), Int(length))) else {
            return .status(.invalidData, "The dispatcher returned invalid JSON.")
        }

        return .value(tree)
    }

    func dispose() {
        instance = nil
        store = nil
    }

    func load(source: Data, call: ModsCall) -> ModsOutcome<ModsJSON> {
        guard source.count <= limits[.moduleBytes] else {
            return .status(.resourceLimit, "The WebAssembly module exceeds its size limit.")
        }

        if let status = ModsWasmLimits.validate(source, limitBytes: limits[.linearMemoryBytes]) {
            return .status(status, "The declared memory section is invalid.")
        }

        let module: Module
        do {
            module = try parseWasm(bytes: [UInt8](source))
        } catch {
            return .status(.invalidData, "The WebAssembly module is invalid: \(error)")
        }

        let installed: Instantiation
        do {
            installed = try instantiate(module, call: call)
        } catch WasmFault.deadline {
            return .status(.resourceLimit, "The WebAssembly module exceeded its wall limit during instantiation.")
        } catch {
            return .status(.invalidData, "The WebAssembly module could not be instantiated: \(error)")
        }
        let store = installed.store
        let instance = installed.instance
        let gate = installed.gate

        guard instance.exports[function: "_start"] == nil else {
            return .status(.invalidData, "The guest is a WASI command module; a reactor is required.")
        }

        if let initialize = instance.exports[function: "_initialize"] {
            do {
                _ = try gate.run { try initialize([]) }
            } catch WasmFault.deadline {
                return .status(.resourceLimit, "The guest initializer exceeded its wall limit.")
            } catch {
                return .status(.internalFailure, "The guest initializer failed.")
            }
        }

        guard let memory = instance.exports[memory: "memory"] else {
            return .status(.unsupported, "The guest does not export memory.")
        }
        guard memory.byteCount <= limits[.linearMemoryBytes] else {
            return .status(.resourceLimit, "The guest memory exceeds its limit.")
        }
        guard let abi = instance.exports[function: "transform_abi_version"] else {
            return .status(.unsupported, "The guest does not export transform_abi_version.")
        }

        do {
            let version = try gate.run { try abi([]) }
            guard version.first?.i32 == UInt32(ModsABI.version) else {
                return .status(.invalidData, "The guest ABI does not match the host ABI.")
            }
        } catch WasmFault.deadline {
            return .status(.resourceLimit, "The guest ABI probe exceeded its wall limit.")
        } catch {
            return .status(.internalFailure, "The guest terminated itself.")
        }
        guard instance.exports[function: "transform_alloc"] != nil else {
            return .status(.unsupported, "The guest does not export transform_alloc.")
        }
        guard instance.exports[function: "transform_dispatch"] != nil else {
            return .status(.unsupported, "The guest does not export transform_dispatch.")
        }

        self.store = store
        self.instance = instance
        return .value(.null)
    }

    private func hostcallFunction(store: Store) -> Function {
        let hostCall = hostCall
        let hostcallGate = hostcallGate
        return Function(
            store: store,
            parameters: Array(repeating: ValueType.i32, count: HostcallSignature.wasmParameters),
            results: [.i64],
        ) { caller, arguments in
            guard hostcallGate.enter() else { return [.i64(0)] }

            defer { hostcallGate.leave() }

            guard arguments.count >= HostcallSignature.declaredParameters,
                  let memory = GuestMemory.memory(in: caller) else {
                return [.i64(0)]
            }

            let capability = GuestMemory.text(memory, GuestSpan(arguments: arguments, pair: 0))
            let method = GuestMemory.text(memory, GuestSpan(arguments: arguments, pair: 1))
            let payload = ModsCodec.parse(GuestMemory.bytes(memory, GuestSpan(arguments: arguments, pair: 2)))
            guard case let .value(value) = hostCall(capability, method, payload) else {
                return [.i64(0)]
            }

            let data = ModsCodec.emit(value)
            guard !data.isEmpty, data.count <= Int(UInt32.max),
                  let alloc = caller.instance?.exports[function: "transform_alloc"],
                  let pointer = (try? alloc.invoke([.i32(UInt32(data.count))]))?.first?.i32,
                  pointer != 0,
                  GuestMemory.write(data, to: memory, at: Int(pointer)) else { return [.i64(0)] }

            return [.i64(UInt64(bitPattern: PackedPointer.pack(pointer: pointer, length: UInt32(data.count))))]
        }
    }

    private func instantiate(_ module: Module, call: ModsCall) throws -> Instantiation {
        let store = Store(engine: Engine(configuration: EngineConfiguration(epochInterruption: true)))
        store.resourceLimiter = WasmMemoryLimit(bytes: limits[.linearMemoryBytes])
        var imports = Imports()
        imports.define(module: "transform_host", name: "call", hostcallFunction(store: store))
        for stub in WasiPreview1.stubs {
            imports.define(
                module: "wasi_snapshot_preview1",
                name: stub.name,
                wasiStub(stub, store: store),
            )
        }

        let gate = WasmCallGate(store: store, call: call)
        let instance = try gate.run { try module.instantiate(store: store, imports: imports) }
        return Instantiation(store: store, instance: instance, gate: gate)
    }

    private func wasiStub(_ stub: WasiPreview1.Stub, store: Store) -> Function {
        Function(
            store: store,
            parameters: stub.signature.parameters,
            results: stub.signature.results,
        ) { caller, arguments in
            try WasiPreview1.perform(stub.behavior, caller: caller, arguments: arguments)
        }
    }
}

enum Wasm {
    private static func noOrigin() -> ModsOrigin? { nil }

    static func make(limits: ModsLimits, hostCall: @escaping Guest.HostCall) -> Guest {
        let state = WasmState(limits: limits, hostCall: hostCall)
        return Guest(
            kind: .wasm,
            load: { data, _, call in state.load(source: data, call: call) },
            call: { capability, version, method, payload, call in
                state.call(capability, version, method, payload, call: call)
            },
            dispose: state.dispose,
            takeOrigin: Self.noOrigin,
        )
    }
}
