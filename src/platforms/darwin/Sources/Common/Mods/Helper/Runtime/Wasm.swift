import Foundation
import Macros
import ModsABI
import ModsSDK
import Synchronization
@_spi(Fuzzing) import WasmKit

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

        let payloadBytes: [UInt8] = payload.map(ModsCodec.emit) ?? Array("{}".utf8)
        let capabilityBytes = Array(capability.utf8)
        let methodBytes = Array(method.utf8)
        let totalBytes = capabilityBytes.count + methodBytes.count + payloadBytes.count
        guard totalBytes <= Int(UInt32.max) else {
            return .status(.resourceLimit, "The call input exceeds guest memory.")
        }

        let gate = WasmCallGate(store: store, call: call)
        let result: [Value]
        do {
            result = try gate.run {
                let base = try alloc([.i32(UInt32(totalBytes))]).first?.i32 ?? 0
                guard base > 0 else { throw WasmFault.allocation }

                let offset = Int(base)
                let payloadOffset = offset + capabilityBytes.count + methodBytes.count
                guard payloadOffset + payloadBytes.count <= memory.byteCount else {
                    throw WasmFault.allocation
                }

                let written = GuestMemory.withSlice(memory) { slice in
                    slice.write(offset: offset, bytes: capabilityBytes)
                        && slice.write(offset: offset + capabilityBytes.count, bytes: methodBytes)
                        && slice.write(offset: payloadOffset, bytes: payloadBytes)
                } ?? false
                guard written else { throw WasmFault.allocation }

                return try dispatch([
                    .i32(base),
                    .i32(UInt32(capabilityBytes.count)),
                    .i32(UInt32(offset + capabilityBytes.count)),
                    .i32(UInt32(methodBytes.count)),
                    .i32(UInt32(payloadOffset)),
                    .i32(UInt32(payloadBytes.count)),
                ])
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
        let declared = HostcallSignature.declaredParameters
        return Function(
            store: store,
            parameters: Array(repeating: ValueType.i32, count: HostcallSignature.wasmParameters),
            results: [.i64],
        ) { caller, arguments in
            guard hostcallGate.enter() else { return [.i64(0)] }

            defer { hostcallGate.leave() }

            guard let memory = caller.instance?.exports[memory: "memory"],
                  arguments.count >= declared else {
                return [.i64(0)]
            }

            let capability = GuestMemory.text(memory, Int(arguments[0].i32), Int(arguments[1].i32))
            let method = GuestMemory.text(memory, Int(arguments[2].i32), Int(arguments[3].i32))
            let payload = ModsCodec.parse(GuestMemory.bytes(memory, Int(arguments[4].i32), Int(arguments[5].i32)))
            guard case let .value(value) = hostCall(capability, method, payload) else {
                return [.i64(0)]
            }

            let data = ModsCodec.emit(value)
            guard !data.isEmpty, data.count <= Int(UInt32.max),
                  let alloc = caller.instance?.exports[function: "transform_alloc"],
                  let pointer = (try? alloc.invoke([.i32(UInt32(data.count))]))?.first?.i32,
                  pointer != 0 else {
                return [.i64(0)]
            }

            let written = GuestMemory.withSlice(memory) { slice in
                slice.write(offset: Int(pointer), bytes: data)
            } ?? false
            guard written else { return [.i64(0)] }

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
