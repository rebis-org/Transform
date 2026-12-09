package import ModsABI
import Foundation

package enum Effect {
    case respond(ModsResponse)
    case exit
}

package final class Reducer {
    private enum Phase {
        case empty
        case loading(Load)
        case ready(Installed)
    }

    private struct Installed {
        let guest: Guest
        let limits: ModsLimits
    }

    private final class Load {
        let id: Int
        let manifest: ModsManifest
        let limits: ModsLimits
        let call: ModsCall
        let serving: Installed?
        var assembler: ModsTransfer.Assembler

        init(id: Int, manifest: ModsManifest, limits: ModsLimits, call: ModsCall, serving: Installed?) {
            self.id = id
            self.manifest = manifest
            self.limits = limits
            self.call = call
            self.serving = serving
            assembler = .init()
        }
    }

    private let cancellation: ModsCancellation
    private let environment: [String: String]
    private let frames: FrameReader
    private let hostVersion: String
    private let output: FileHandle
    private var currentCall: ModsCall?
    private var nextHostcallID = -1
    private var phase: Phase = .empty

    init(
        cancellation: ModsCancellation,
        frames: FrameReader,
        output: FileHandle,
        environment: [String: String],
        hostVersion: String,
    ) {
        self.cancellation = cancellation
        self.frames = frames
        self.output = output
        self.environment = environment
        self.hostVersion = hostVersion
    }

    var installedLimits: ModsLimits? {
        guard case let .ready(installed) = phase else { return nil }

        return installed.limits
    }

    func handle(_ request: ModsRequest) -> ModsResponse {
        guard let call = beginCall(request.id, limits: limits) else {
            return identifierRefusal(request.id)
        }

        currentCall = call
        defer {
            currentCall = nil
            _ = cancellation.finish(call)
        }

        return answer(request, call: call)
    }

    func reduce(_ kind: ModsFrameKind, _ payload: [UInt8]) -> [Effect] {
        switch kind {
        case .request:
            guard let tree = ModsCodec.parse(payload), let request = ModsRequest(tree) else {
                return [
                    .respond(ModsResponse(
                        id: 0,
                        status: .invalidRequest,
                        diagnostic: "The frame is not a Mods request.",
                    )),
                ]
            }

            if request.capability == ModsControl.capability,
               request.method == ModsControl.load.rawValue,
               request.abi == ModsABI.version {
                return beginLoad(request)
            }

            guard let call = beginCall(request.id, limits: ready?.limits ?? .defaults) else {
                return [.respond(identifierRefusal(request.id))]
            }

            var effects = serve(call: call) { answer(request, call: call) }
            if request.capability == ModsControl.capability, request.method == ModsControl.shutdown.rawValue {
                effects.append(.exit)
            }
            return effects

        case .cancel:
            guard let tree = ModsCodec.parse(payload), let cancel = ModsCancel(tree) else { return [] }

            cancellation.cancel(cancel.id)
            return []

        case .transferBegin:
            return beginTransfer(payload)

        case .transferChunk:
            return appendChunk(payload)

        case .transferEnd:
            return finishTransfer()

        case .hostcallRequest, .hostcallResponse, .response:
            return [
                .respond(ModsResponse(
                    id: 0,
                    status: .invalidRequest,
                    diagnostic: "The frame does not belong to an open exchange.",
                )),
            ]
        }
    }

    private var limits: ModsLimits {
        switch phase {
        case .empty:
            .defaults

        case let .loading(load):
            load.limits

        case let .ready(installed):
            installed.limits
        }
    }

    private var ready: Installed? {
        switch phase {
        case .empty:
            nil

        case let .loading(load):
            load.serving

        case let .ready(installed):
            installed
        }
    }

    private func beginCall(_ id: Int, limits: ModsLimits) -> ModsCall? {
        let seconds = Double(limits[.callWallMilliseconds]) / 1_000
        return cancellation.begin(id, deadline: ProcessInfo.processInfo.systemUptime + seconds)
    }

    private func identifierRefusal(_ id: Int) -> ModsResponse {
        ModsResponse(
            id: id,
            status: .invalidRequest,
            diagnostic: "The request identifier is not increasing.",
        )
    }

    private func serve(call: ModsCall, answer: () -> ModsResponse) -> [Effect] {
        currentCall = call
        defer { currentCall = nil }

        if call.takeStopped() {
            _ = cancellation.finish(call)
            return []
        }

        let response = answer()
        return cancellation.finish(call) ? [] : [.respond(response)]
    }

    private func answer(_ request: ModsRequest, call: ModsCall) -> ModsResponse {
        guard request.abi == ModsABI.version else {
            return request.answer(
                .unsupported,
                diagnostic: "ABI \(request.abi) is not supported; this helper is ABI \(ModsABI.version).",
            )
        }

        if request.capability != ModsControl.capability {
            if let refusal = ModsPosture.refusal(environment: environment) {
                return request.answer(.denied, diagnostic: refusal.rawValue)
            }
            return guest(request, call: call)
        }

        switch request.method {
        case ModsControl.hello.rawValue:
            return hello(request)

        case ModsControl.load.rawValue:
            return request.answer(.ok)

        case ModsControl.ping.rawValue:
            return request.answer(.ok, value: .object(["pong": .bool(true), "guest": .bool(ready != nil)]))

        case ModsControl.shutdown.rawValue:
            return request.answer(.ok)

        default:
            return request.answer(
                .unsupported,
                diagnostic: "The helper control method \(request.method) is unknown.",
            )
        }
    }

    private func hello(_ request: ModsRequest) -> ModsResponse {
        if let refusal = ModsPosture.refusal(environment: environment) {
            return request.answer(.denied, diagnostic: refusal.rawValue)
        }

        guard let payload = request.payload, let hello = ModsHello(payload) else {
            return request.answer(.invalidRequest, diagnostic: "The hello payload is missing or invalid.")
        }

        let validation = ModsValidator.status(of: hello)
        var diagnostics = [
            "hostVersion=\(hello.hostVersion)",
            "abi=\(hello.abi)",
            "capabilities=\(hello.capabilities.count)",
            "frontends=\(Frontends.names.joined(separator: ","))",
        ]
        if let validation {
            diagnostics.append("validation=\(validation.rawValue)")
            return request.answer(validation, diagnostic: "The handshake does not match this helper.")
        }

        let ready = ModsReady(
            abi: ModsABI.version,
            capabilities: capabilitySummaries(),
            diagnostics: diagnostics,
        )
        return request.answer(.ok, value: ready.tree)
    }

    private func capabilitySummaries() -> [ModsCapabilitySummary] {
        ModsABI.active.map { summary($0, state: "active") }
            + ModsABI.reserved.map { summary($0, state: "reserved") }
    }

    private func summary(_ id: ModsCapabilityID, state: String) -> ModsCapabilitySummary {
        let descriptor = ModsABI.capability(id)
        return ModsCapabilitySummary(
            capability: descriptor.name,
            version: descriptor.version,
            state: state,
        )
    }

    private func guest(_ request: ModsRequest, call: ModsCall) -> ModsResponse {
        guard let id = ModsCapabilityID(name: request.capability),
              ModsABI.method(named: request.capability + "." + request.method) != nil else {
            return request.answer(.unsupported, diagnostic: "The capability or method is not supported.")
        }

        let descriptor = ModsABI.capability(id)
        guard !descriptor.isReserved else {
            return request.answer(.unsupported, diagnostic: "The capability or method is not supported.")
        }
        guard descriptor.direction == .modToHost else {
            return request.answer(.unsupported, diagnostic: "The capability is served by the host, not by a mod.")
        }
        guard request.version == descriptor.version else {
            return request.answer(.unsupported, diagnostic: "The capability version is not supported.")
        }
        guard let guest = ready?.guest else {
            return request.answer(.unsupported, diagnostic: "No guest frontend is loaded.")
        }

        switch guest.call(request.capability, request.version, request.method, request.payload, call) {
        case let .value(value):
            return request.answer(.ok, value: value)

        case let .status(status, diagnostic):
            return request.answer(status, diagnostic: diagnostic, origin: guest.takeOrigin())
        }
    }

    private func beginLoad(_ request: ModsRequest) -> [Effect] {
        if let refusal = ModsPosture.refusal(environment: environment) {
            return [.respond(request.answer(.denied, diagnostic: refusal.rawValue))]
        }
        if case .loading = phase {
            return [.respond(request.answer(.invalidRequest, diagnostic: "A load is already in progress."))]
        }
        guard let payload = request.payload, let manifest = ModsManifest(payload) else {
            return [.respond(request.answer(.invalidRequest, diagnostic: "The load payload is missing or invalid."))]
        }

        if let status = ModsValidator.status(of: manifest) {
            return [.respond(request.answer(status, diagnostic: "The manifest is not valid."))]
        }

        let limits = ModsLimits.normalize(manifest.tree["limits"] ?? .object([:]))
        guard let call = beginCall(request.id, limits: limits) else {
            return [.respond(identifierRefusal(request.id))]
        }

        let loading = Load(
            id: request.id,
            manifest: manifest,
            limits: limits,
            call: call,
            serving: ready,
        )
        currentCall = call
        phase = .loading(loading)
        return []
    }

    private func beginTransfer(_ payload: [UInt8]) -> [Effect] {
        guard case let .loading(load) = phase else {
            let response = ModsResponse(
                id: 0,
                status: .invalidRequest,
                diagnostic: "The transfer does not belong to an open load.",
            )
            return [.respond(response)]
        }
        guard let tree = ModsCodec.parse(payload), let declaration = ModsLoadRequest(tree) else {
            return loadFailure(load, .invalidRequest, "The transfer declaration is invalid.")
        }
        guard !load.call.isTripped else {
            return loadFailure(load, .cancelled, "The load was cancelled.")
        }
        guard declaration.frontend == load.manifest.frontend else {
            return loadFailure(load, .invalidData, "The declared frontend does not match the manifest.")
        }
        guard declaration.totalBytes >= 0 else {
            return loadFailure(load, .invalidRequest, "The transfer declaration is invalid.")
        }

        let capacity = switch load.manifest.frontend {
        case .javaScript:
            load.limits[.sourceBytes]

        case .wasm:
            load.limits[.moduleBytes]
        }
        guard declaration.totalBytes <= capacity else {
            return loadFailure(load, .resourceLimit, "The transfer exceeds its frontend bound.")
        }

        if let status = load.assembler.begin(
            totalBytes: declaration.totalBytes,
            digest: declaration.digest,
            capacity: capacity,
        ) {
            return loadFailure(load, status, "The transfer exceeds its frontend bound.")
        }
        return []
    }

    private func appendChunk(_ payload: [UInt8]) -> [Effect] {
        guard case let .loading(load) = phase else { return [] }
        guard !load.call.isTripped else {
            return loadFailure(load, .cancelled, "The load was cancelled.")
        }

        if let status = load.assembler.append(payload) {
            return loadFailure(load, status, "A transfer chunk exceeds the declared size.")
        }
        return []
    }

    private func finishTransfer() -> [Effect] {
        guard case let .loading(load) = phase else { return [] }
        guard !load.call.isTripped else {
            return loadFailure(load, .cancelled, "The load was cancelled.")
        }

        currentCall = load.call
        var finished = ModsTransfer.Assembler()
        swap(&load.assembler, &finished)
        switch finished.finish() {
        case let .status(status, diagnostic):
            return loadFailure(load, status, diagnostic)

        case let .value(bytes):
            let hostCall: Guest.HostCall = { [weak self] capability, method, payload in
                guard let self else { return .status(.unavailable, "The helper is gone.") }

                return hostcall(capability, method, payload)
            }
            let newGuest = Frontends.make(load.manifest.frontend, limits: load.limits, hostCall: hostCall)
            switch newGuest.load(Data(bytes), load.manifest.entry, load.call) {
            case let .status(status, diagnostic):
                let origin = newGuest.takeOrigin()
                newGuest.dispose()
                return loadFailure(load, status, diagnostic, origin: origin)

            case .value:
                load.serving?.guest.dispose()
                phase = .ready(Installed(guest: newGuest, limits: load.limits))
                let ready = ModsReady(
                    abi: ModsABI.version,
                    capabilities: capabilitySummaries(),
                    diagnostics: [
                        "frontend=\(load.manifest.frontend.rawValue)",
                        "frontendKind=\(newGuest.kind.rawValue)",
                        "helperVersion=\(hostVersion)",
                        "moduleBytes=\(bytes.count)",
                    ],
                )
                let stopped = cancellation.finish(load.call)
                currentCall = nil
                return stopped ? [] : [.respond(ModsResponse(id: load.id, status: .ok, value: ready.tree))]
            }
        }
    }

    private func loadFailure(
        _ load: Load,
        _ status: ModsStatus,
        _ diagnostic: String,
        origin: ModsOrigin? = nil,
    ) -> [Effect] {
        currentCall = nil
        if let serving = load.serving {
            phase = .ready(serving)
        } else {
            phase = .empty
        }
        let stopped = cancellation.finish(load.call)
        guard !stopped else { return [] }

        let response = ModsResponse(
            id: load.id,
            status: status,
            diagnostic: diagnostic,
            origin: origin,
        )
        return [.respond(response)]
    }

    private func hostcall(
        _ capability: String,
        _ method: String,
        _ payload: ModsJSON?,
    ) -> ModsOutcome<ModsJSON> {
        let id = nextHostcallID
        nextHostcallID -= 1
        let request = ModsRequest(capability: capability, method: method, id: id, payload: payload)
        if ModsFrame.write(kind: .hostcallRequest, payload: ModsCodec.emit(request.tree), to: output) != nil {
            return .status(.unavailable, "A hostcall request could not be written.")
        }

        let isHostcallResponse: (ModsFrameRead) -> Bool = { read in
            guard case let .frame(kind, _) = read else { return true }

            return kind == .hostcallResponse || kind == .cancel
        }

        let deadline = currentCall?.deadline ?? .infinity
        while true {
            guard let read = frames.take(matching: isHostcallResponse, until: deadline) else {
                return .status(.resourceLimit, "The hostcall exceeded the call's wall limit.")
            }

            switch read {
            case let .frame(kind, bytes):
                if kind == .cancel {
                    if let tree = ModsCodec.parse(bytes), let cancel = ModsCancel(tree) {
                        cancellation.cancel(cancel.id)
                    }
                    if currentCall?.isTripped == true {
                        return .status(.cancelled, "The call was cancelled during a hostcall.")
                    }
                    continue
                }
                guard let tree = ModsCodec.parse(bytes), let response = ModsResponse(tree) else {
                    return .status(.internalFailure, "A hostcall response is malformed.")
                }
                guard response.id == id else { continue }
                guard response.status == .ok else {
                    return .status(response.status, response.diagnostic ?? "The hostcall failed.")
                }

                return .value(response.value ?? .null)

            case let .refused(status, diagnostic):
                return .status(status, diagnostic)

            case .end:
                return .status(.unavailable, "The host closed the connection during a hostcall.")
            }
        }
    }
}
