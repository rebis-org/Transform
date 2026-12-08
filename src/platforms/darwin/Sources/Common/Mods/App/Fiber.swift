import Backend
import Foundation
import ModsABI
import ModsSDK
import Shared
import Substrate

@MainActor
final class ModsFiber {
    struct Slot: Equatable {
        let bytes: [UInt8]
        let digest: UInt64
        let identity: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity == rhs.identity
        }
    }

    let discovered: ModsDiscoveredMod
    let helperURL: URL?
    let transportFactory: @MainActor (URL) -> any ModsTransport
    let limits: @MainActor () -> [String: Int]

    var sessionLimits: ModsLimits {
        ModsLimits.effective(user: limits(), manifest: discovered.manifest.limits)
    }

    private var transport: any ModsTransport?
    private var effects: [() -> Void] = []
    private(set) var rules: [Exclusions.Rule] = []
    private let hostcall = HostcallReducer()
    private(set) var effectiveLimits = ModsLimits.defaults

    private var lastGood: Slot?
    private(set) var moduleEpoch = 0

    private var nextCallID = 1

    init(
        discovered: ModsDiscoveredMod,
        helperURL: URL?,
        transportFactory: @escaping @MainActor (URL) -> any ModsTransport,
        limits: @escaping @MainActor () -> [String: Int],
    ) {
        self.discovered = discovered
        self.helperURL = helperURL
        self.transportFactory = transportFactory
        self.limits = limits
    }

    func activate() async -> (state: ModsSnapshot.State, message: String?) {
        if transport != nil {
            await deactivate()
        }

        let outcome = await start()
        if outcome.state == .failed {
            await deactivate()
        }
        return outcome
    }

    private func start() async -> (state: ModsSnapshot.State, message: String?) {
        guard #available(macOS 15, *) else {
            return (.failed, "Mods require macOS 15.")
        }
        guard let helperURL else {
            return (.failed, "The Mods helper is missing from the application.")
        }

        let effective = sessionLimits
        let prepared: Slot
        do {
            let values = try discovered.entry.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, values.fileSize == discovered.entrySize else {
                return (.failed, "The mod source changed after discovery.")
            }
            guard discovered.entrySize <= effective[.moduleBytes] else {
                return (.failed, "The mod source exceeds the module bound.")
            }

            let bytes = try [UInt8](Data(contentsOf: discovered.entry))
            guard bytes.count == discovered.entrySize else {
                return (.failed, "The mod source changed after discovery.")
            }

            let identity = Digest.hex(Data(bytes))
            prepared = Slot(bytes: bytes, digest: ModsTransfer.digest(bytes), identity: identity)
        } catch {
            return (.failed, String(describing: error))
        }

        effectiveLimits = effective
        hostcall.setLimits(effective)
        hostcall.setDeclaredCapabilities(Set(discovered.manifest.capabilities.map(\.capability)))

        let transport = transportFactory(helperURL)
        self.transport = transport
        let reducer = hostcall
        await transport.setHostcallHandler { request in
            reducer.response(for: request)
        }

        do {
            try await transport.start()
            try await handshake(transport, limits: effective)

            let ladder = if let lastGood, lastGood != prepared {
                [prepared, lastGood]
            } else {
                [prepared]
            }
            for slot in ladder {
                let outcome = await load(slot, limits: effective, transport: transport)
                guard outcome.loaded else { continue }

                lastGood = slot

                let previousEpoch = moduleEpoch
                moduleEpoch += 1

                effects.append { [weak reducer] in reducer?.clearArchive() }
                let message: String? = if slot == prepared {
                    outcome.message
                } else {
                    "The current source did not load; the previous module (epoch \(previousEpoch)) serves this session."
                }
                return (.active, message)
            }
            return (.failed, "The mod did not load.")
        } catch {
            Log.shared.emit(
                "mods.activation.status",
                category: .mods,
                level: .error,
                fields: [
                    "id": .text(discovered.manifest.id),
                    "status": .text(error.status.rawValue),
                ],
            )
            return (.failed, error.description)
        }
    }

    private func handshake(
        _ transport: any ModsTransport,
        limits: ModsLimits,
    ) async throws(ModsSessionError) {
        let response = try await transport.request(ModsHandshake.request, deadline: deadline(in: limits))
        guard response.status == .ok else {
            throw ModsSessionError.protocolViolation(response.diagnostic ?? "The helper rejected the handshake.")
        }
    }

    private func deadline(in limits: ModsLimits) -> Duration {
        .milliseconds(limits[.callWallMilliseconds]) + Self.answerGrace
    }

    private static let answerGrace: Duration = .milliseconds(250)

    private func load(
        _ slot: Slot,
        limits: ModsLimits,
        transport: any ModsTransport,
    ) async -> (loaded: Bool, message: String?) {
        let declaration = ModsLoadRequest(
            frontend: discovered.manifest.frontend,
            totalBytes: slot.bytes.count,
            digest: slot.digest,
        )
        var frames: [(ModsFrameKind, [UInt8])] = [
            (.transferBegin, ModsCodec.emit(declaration.tree)),
        ]
        for chunk in ModsTransfer.chunks(slot.bytes) {
            guard chunk.count <= ModsWire.maxPayloadBytes else {
                return (false, ModsStatus.resourceLimit.rawValue)
            }

            frames.append((.transferChunk, chunk))
        }
        frames.append((.transferEnd, []))

        let loadResponse: ModsResponse
        do {
            loadResponse = try await transport.stream(
                ModsRequest(
                    capability: ModsControl.capability,
                    method: ModsControl.load.rawValue,
                    id: callID(),
                    payload: discovered.manifest.tree(limits: limits.entries),
                ),
                frames: frames,
                deadline: deadline(in: limits),
            )
        } catch {
            Log.shared.emit(
                "mods.load.error",
                category: .mods,
                level: .error,
                message: String(describing: error),
                fields: ["id": .text(discovered.manifest.id)],
                error: error,
            )
            return (false, String(describing: error))
        }
        guard loadResponse.status == .ok else {
            logFailure(loadResponse, method: ModsControl.load.rawValue)
            return (false, describe(loadResponse, fallback: "The helper did not load the mod."))
        }

        let rulesName = ModsABI.capability(.rules).name
        guard discovered.manifest.capabilities.contains(where: { $0.capability == rulesName }) else {
            rules = []
            return (true, nil)
        }

        let rulesResponse: ModsResponse
        do {
            rulesResponse = try await transport.request(
                ModsRequest(
                    capability: rulesName,
                    method: ModsABI.method(.rulesList).name,
                    id: callID(),
                    payload: nil,
                ),
                deadline: deadline(in: limits),
            )
        } catch {
            rules = []
            return (true, "The rules answer failed: \(String(describing: error))")
        }
        guard rulesResponse.status == .ok,
              let tree = rulesResponse.value?["rules"],
              let decoded = ModsCodec.decode([Rule].self, from: tree) else {
            rules = []
            logFailure(rulesResponse, method: ModsABI.method(.rulesList).name)
            return (true, "The rules answer failed: \(describe(rulesResponse, fallback: rulesResponse.status.rawValue))")
        }

        let compiled = compile(decoded)
        rules = compiled.kept
        guard compiled.dropped > 0 else { return (true, nil) }

        let suffix = compiled.dropped == 1 ? "was" : "were"
        return (true, "\(compiled.dropped) rule\(compiled.dropped == 1 ? "" : "s") did not compile and \(suffix) dropped.")
    }

    private func compile(_ rules: [Rule]) -> (kept: [Exclusions.Rule], dropped: Int) {
        var kept: [Exclusions.Rule] = []
        var dropped = 0
        for rule in rules {
            let kind: Exclusions.Rule.Kind = rule.kind == .glob ? .glob : .regex
            if Exclusions.validate(rule.pattern, kind: kind, tokens: []) != nil {
                dropped += 1
                continue
            }

            kept.append(Exclusions.Rule(
                name: rule.name,
                pattern: rule.pattern,
                kind: kind,
                negation: rule.negation,
                isEnabled: rule.enabled,
            ))
        }
        return (kept, dropped)
    }

    func setArchive(_ access: ModsClient.ArchiveAccess?, entries: [StdKitListedEntry]) {
        hostcall.setArchive(access, entries: entries)
    }

    func clearArchive() {
        hostcall.clearArchive()
    }

    func call(_ id: ModsMethodID, payload: ModsJSON?) async -> ModsResponse? {
        let method = ModsABI.method(id).name
        guard let transport else {
            Log.shared.emit(
                "mods.call.transportMissing",
                category: .mods,
                level: .error,
                fields: ["method": .text(method)],
            )
            return nil
        }

        let response: ModsResponse
        do {
            response = try await transport.request(
                ModsRequest(
                    capability: ModsABI.capability(id.capability).name,
                    method: method,
                    id: callID(),
                    payload: payload,
                ),
                deadline: deadline(in: effectiveLimits),
            )
        } catch {
            Log.shared.emit(
                "mods.call.transportFailed",
                category: .mods,
                level: .error,
                fields: ["method": .text(method)],
            )
            return nil
        }

        if response.status != .ok {
            logFailure(response, method: method)
        }
        return response
    }

    private func callID() -> Int {
        defer { nextCallID += 1 }

        return nextCallID
    }

    private func describe(_ response: ModsResponse, fallback: String) -> String {
        let detail = response.diagnostic ?? fallback
        guard let origin = response.origin else { return detail }

        return "\(detail) (\(origin.source):\(origin.line):\(origin.column))"
    }

    private func logFailure(_ response: ModsResponse, method: String) {
        var fields: [String: FieldValue] = [
            "id": .text(discovered.manifest.id),
            "frame": .integer(Int64(response.id)),
            "method": .text(method),
            "status": .text(response.status.rawValue),
        ]
        if let origin = response.origin {
            fields["source"] = .text(origin.source)
            fields["line"] = .integer(Int64(origin.line))
            fields["column"] = .integer(Int64(origin.column))
        }
        Log.shared.emit(
            "mods.call.failed",
            category: .mods,
            level: .error,
            message: response.diagnostic ?? "The mod call failed.",
            fields: fields,
        )
    }

    func deactivate() async {
        for effect in effects.reversed() {
            effect()
        }
        effects.removeAll()
        rules = []
        await transport?.shutdown()
        transport = nil
    }
}
