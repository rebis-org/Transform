import Foundation
import ModsABI

struct Guest {
    typealias Load = (Data, String, ModsCall) -> ModsOutcome<ModsJSON>
    typealias HostCall = (String, String, ModsJSON?) -> ModsOutcome<ModsJSON>
    typealias Call = (String, Int, String, ModsJSON?, ModsCall) -> ModsOutcome<ModsJSON>
    typealias Dispose = () -> Void
    typealias TakeOrigin = () -> ModsOrigin?

    let kind: ModsFrontend
    let load: Load
    let call: Call
    let dispose: Dispose
    let takeOrigin: TakeOrigin
}

enum Frontends {
    static func make(
        _ frontend: ModsFrontend,
        limits: ModsLimits,
        hostCall: @escaping Guest.HostCall,
    ) -> Guest {
        switch frontend {
        case .javaScript:
            JavaScript.make(limits: limits, hostCall: hostCall)

        case .wasm:
            Wasm.make(limits: limits, hostCall: hostCall)
        }
    }

    static var names: [String] {
        var names: [String] = []
        #if canImport(CQuickJS)
            names.append(ModsFrontend.javaScript.rawValue)
        #endif
        #if canImport(WasmKit)
            names.append(ModsFrontend.wasm.rawValue)
        #endif
        return names
    }
}
