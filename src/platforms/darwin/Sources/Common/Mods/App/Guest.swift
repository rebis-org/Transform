public import ModsABI
public import ModsSDK
import Backend
import Foundation
import Shared
import Substrate

public typealias ModsHostcallHandler = @Sendable (ModsRequest) async -> ModsResponse

public enum ModsHostcall {
    public static let unsupported: ModsHostcallHandler = { request in
        request.answer(.unsupported, diagnostic: "No hostcall handler is installed.")
    }
}

enum ModsListing {
    static func encode(format: String, pathComponents: [String], entries: [ModsSDK.Entry]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64 + entries.count * 192)
        bytes.append(0x7B)
        append("format", into: &bytes)
        ModsCodec.writeString(format, into: &bytes)
        bytes.append(0x2C)
        append("pathComponents", into: &bytes)
        bytes.append(0x5B)
        for (index, component) in pathComponents.enumerated() {
            if index > 0 { bytes.append(0x2C) }
            ModsCodec.writeString(component, into: &bytes)
        }
        bytes.append(0x5D)
        bytes.append(0x2C)
        append("entries", into: &bytes)
        bytes.append(0x5B)
        for (index, entry) in entries.enumerated() {
            if index > 0 { bytes.append(0x2C) }
            entry.encode(into: &bytes)
        }
        bytes.append(0x5D)
        bytes.append(0x7D)
        return bytes
    }

    private static func append(_ key: String, into bytes: inout [UInt8]) {
        ModsCodec.writeString(key, into: &bytes)
        bytes.append(0x3A)
    }

    static func entry(_ listed: borrowing StdKitListedEntry, ordinal: Int) -> ModsSDK.Entry {
        ModsSDK.Entry(
            ordinal: ordinal,
            path: listed.name,
            kind: ModsSDK.Entry.Kind(rawValue: listed.kind?.rawValue ?? "file") ?? .file,
            isDirectory: listed.isDirectory,
            size: listed.size,
            compressedSize: listed.compressedSize,
            compressionMethod: listed.compressionMethod,
            linkName: listed.linkName,
            modificationTime: listed.modificationTime,
            isEncrypted: listed.isEncrypted,
        )
    }

    static func isCoded(_ entry: borrowing ModsSDK.Entry) -> Bool {
        entry.isEncrypted || (entry.compressionMethod.map { !$0.isEmpty && $0 != "store" } ?? false)
    }

    static func status(of error: borrowing StdKitError) -> ModsStatus {
        switch error.code {
        case .cryptoKDFLimit, .cryptoPasswordLifetime, .cryptoUnsupportedAlgorithm,
             .passwordRequired, .unsupportedOperation, .wrongPassword:
            .unsupported

        case .integrityFailure, .invalidCall, .invalidData, .invalidOutput:
            .invalidData

        case .insufficientCapacity, .insufficientWorkspace, .resourceLimit:
            .resourceLimit

        case .cancelled:
            .cancelled

        case .ioFailure, .rollbackFailure:
            .unavailable

        case .internalFailure:
            .internalFailure

        case .conflict:
            ModsStatus.conflict
        }
    }
}

extension ModsSDK.Entry {
    public init?(span: Span<UInt8>) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(span.count)
        for position in 0 ..< span.count { bytes.append(span[position]) }

        var scanner = ModsJSONScanner(bytes)
        self.init(scanner: &scanner)
    }

    init?(scanner: inout ModsJSONScanner) {
        var ordinal: Int?
        var path: String?
        var name: String?
        var kind: ModsSDK.Entry.Kind?
        var isDirectory: Bool?
        var size: UInt64?
        var compressedSize: UInt64?
        var compressionMethod: String?
        var linkName: String?
        var modificationTime: UInt64?
        var isEncrypted: Bool?

        let parsed = scanner.object { scanner, key in
            switch key {
            case "ordinal":
                ordinal = scanner.integer()
                return ordinal != nil

            case "path":
                guard let value = scanner.string() else { return false }

                path = value
                return true

            case "name":
                guard let value = scanner.string() else { return false }

                name = value
                return true

            case "kind":
                guard let value = scanner.string(), let parsed = Self.Kind(rawValue: value) else {
                    return false
                }

                kind = parsed
                return true

            case "isDirectory":
                guard let value = scanner.bool() else { return false }

                isDirectory = value
                return true

            case "size":
                size = scanner.unsigned()
                return size != nil

            case "compressedSize":
                compressedSize = scanner.unsigned()
                return compressedSize != nil

            case "compressionMethod":
                guard let value = scanner.string() else { return false }

                compressionMethod = value
                return true

            case "linkName":
                guard let value = scanner.string() else { return false }

                linkName = value
                return true

            case "modificationTime":
                modificationTime = scanner.unsigned()
                return modificationTime != nil

            case "isEncrypted":
                guard let value = scanner.bool() else { return false }

                isEncrypted = value
                return true

            default:
                return scanner.skipValue()
            }
        }
        guard parsed, let ordinal, let path, let name, let kind, let isDirectory, let isEncrypted else {
            return nil
        }

        self.init(
            ordinal: ordinal,
            path: path,
            name: name,
            kind: kind,
            isDirectory: isDirectory,
            size: size,
            compressedSize: compressedSize,
            compressionMethod: compressionMethod,
            linkName: linkName,
            modificationTime: modificationTime,
            isEncrypted: isEncrypted,
        )
    }

    func encode(into bytes: inout [UInt8]) {
        bytes.append(0x7B)
        var first = true
        append("ordinal", into: &bytes, first: &first)
        appendNumber(ordinal, into: &bytes)
        append("path", into: &bytes, first: &first)
        ModsCodec.writeString(path, into: &bytes)
        append("name", into: &bytes, first: &first)
        ModsCodec.writeString(name, into: &bytes)
        append("kind", into: &bytes, first: &first)
        ModsCodec.writeString(kind.rawValue, into: &bytes)
        append("isDirectory", into: &bytes, first: &first)
        appendBool(isDirectory, into: &bytes)
        if let size {
            append("size", into: &bytes, first: &first)
            appendNumber(size, into: &bytes)
        }
        if let compressedSize {
            append("compressedSize", into: &bytes, first: &first)
            appendNumber(compressedSize, into: &bytes)
        }
        if let compressionMethod {
            append("compressionMethod", into: &bytes, first: &first)
            ModsCodec.writeString(compressionMethod, into: &bytes)
        }
        if let linkName {
            append("linkName", into: &bytes, first: &first)
            ModsCodec.writeString(linkName, into: &bytes)
        }
        if let modificationTime {
            append("modificationTime", into: &bytes, first: &first)
            appendNumber(modificationTime, into: &bytes)
        }
        append("isEncrypted", into: &bytes, first: &first)
        appendBool(isEncrypted, into: &bytes)
        bytes.append(0x7D)
    }

    private func append(_ key: String, into bytes: inout [UInt8], first: inout Bool) {
        if !first { bytes.append(0x2C) }
        first = false
        ModsCodec.writeString(key, into: &bytes)
        bytes.append(0x3A)
    }

    private func appendNumber(_ value: Int, into bytes: inout [UInt8]) {
        bytes.append(contentsOf: String(value).utf8)
    }

    private func appendNumber(_ value: UInt64, into bytes: inout [UInt8]) {
        bytes.append(contentsOf: String(value).utf8)
    }

    private func appendBool(_ value: Bool, into bytes: inout [UInt8]) {
        bytes.append(contentsOf: (value ? "true" : "false").utf8)
    }
}

final class HostcallReducer: Sendable {
    private struct Archive: Sendable {
        let access: ModsClient.ArchiveAccess
        let entries: [ModsSDK.Entry]
        var calls = 0
        var bytes = 0
    }

    private struct State: Sendable {
        var archive: Archive?
        var limits = ModsLimits.defaults
        var declared: Set<String> = []
        var logs = 0
    }

    private static let logBudget = 32

    private let state = Locked(State())

    func setLimits(_ limits: ModsLimits) {
        state.withLock { state in
            state.limits = limits
            state.logs = 0
        }
    }

    func setDeclaredCapabilities(_ names: Set<String>) {
        state.withLock { $0.declared = names }
    }

    func setArchive(_ access: ModsClient.ArchiveAccess?, entries: [StdKitListedEntry]) {
        state.withLock { state in
            guard let access else {
                state.archive = nil
                return
            }

            state.archive = Archive(
                access: access,
                entries: entries.enumerated().map { ModsListing.entry($0.element, ordinal: $0.offset) },
            )
        }
    }

    func clearArchive() {
        state.withLock { $0.archive = nil }
    }

    func response(for request: borrowing ModsRequest) -> ModsResponse {
        state.withLock { state in
            Self.reduce(&state, request)
        }
    }

    private static func reduce(_ state: inout State, _ request: borrowing ModsRequest) -> ModsResponse {
        guard let id = ModsABI.method(named: request.capability + "." + request.method) else {
            return request.answer(.unsupported)
        }

        let method = ModsABI.method(id)
        let capability = ModsABI.capability(method.capability)
        guard request.abi == ModsABI.version,
              !capability.isReserved,
              request.version == capability.version else {
            return request.answer(.unsupported)
        }

        if method.capability == .archive, !state.declared.contains(capability.name) {
            return request.answer(.unsupported, diagnostic: "The session did not declare the archive capability.")
        }

        switch id {
        case .logWrite:
            guard state.logs < logBudget else {
                return request.answer(.resourceLimit)
            }

            state.logs += 1
            guard let payload = request.payload else {
                return request.answer(.ok)
            }

            let level = payload["level"]?.stringValue.flatMap(Level.init(rawValue:)) ?? .info
            let message = ModsText.sanitized(
                payload["message"]?.stringValue ?? "",
                limit: state.limits[.labelBytes],
            )
            Log.shared.emit("mods.guest.log", category: .mods, level: level, message: message)
            return request.answer(.ok)

        case .archiveInfo:
            guard let scope = state.archive, let info = scope.access.info() else {
                return request.answer(.unavailable)
            }

            return request.answer(value: ModsCodec.encode(
                ArchiveInfo(format: info.format, entryCount: info.entryCount),
            ))

        case .archiveEntry:
            guard let scope = state.archive else {
                return request.answer(.unavailable)
            }
            guard let index = request.payload?.int("ordinal"),
                  scope.entries.indices.contains(index) else {
                return request.answer(.invalidRequest)
            }

            return request.answer(value: ModsCodec.encode(scope.entries[index]))

        case .archiveRead:
            guard let window = ReadWindow(request.payload) else {
                return request.answer(.invalidRequest)
            }

            return read(&state, request, window)

        default:
            return request.answer(.unsupported)
        }
    }

    private struct ReadWindow {
        let ordinal: Int
        let offset: Int
        let length: Int

        init?(_ payload: ModsJSON?) {
            guard let ordinal = payload?.int("ordinal"),
                  let offset = payload?.int("offset"),
                  let length = payload?.int("length") else {
                return nil
            }

            self.ordinal = ordinal
            self.offset = offset
            self.length = length
        }
    }

    private static func read(_ state: inout State, _ request: ModsRequest, _ window: ReadWindow) -> ModsResponse {
        guard let scope = state.archive else {
            return request.answer(.unavailable)
        }
        guard window.offset >= 0, window.length >= 0, scope.entries.indices.contains(window.ordinal) else {
            return request.answer(.invalidRequest)
        }
        guard !ModsListing.isCoded(scope.entries[window.ordinal]) else {
            return request.answer(.unsupported, diagnostic: "A compressed or encrypted entry is not readable by a mod.")
        }
        guard window.length <= state.limits[.readBytes] else {
            return request.answer(.resourceLimit, diagnostic: "A read exceeds the per-read byte bound.")
        }
        guard scope.calls < state.limits[.readCalls] else {
            return request.answer(.resourceLimit, diagnostic: "The read-call budget is spent.")
        }
        guard scope.bytes + window.length <= state.limits[.readBudgetBytes] else {
            return request.answer(.resourceLimit, diagnostic: "The read byte budget is spent.")
        }
        guard let result = scope.access.read(window.ordinal, window.offset, window.length) else {
            return request.answer(.unavailable)
        }

        state.archive?.calls = scope.calls + 1
        state.archive?.bytes = scope.bytes + window.length
        return switch result {
        case let .success(data):
            request.answer(value: .object(["data": .string(data.base64EncodedString())]))

        case let .failure(error):
            request.answer(ModsListing.status(of: error), diagnostic: error.errorDescription)
        }
    }
}

@MainActor
final class ModsGuest {
    struct Slot: Equatable {
        let bytes: [UInt8]
        let digest: UInt64
        let identity: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity == rhs.identity
        }
    }

    let package: ModsPackage
    let helperURL: URL?
    let transportFactory: @MainActor (URL) -> any ModsTransport
    let limits: @MainActor () -> [String: Int]

    var sessionLimits: ModsLimits {
        ModsLimits.effective(user: limits(), manifest: package.manifest.limits)
    }

    private var transport: any ModsTransport?
    private var effects: [() -> Void] = []
    private(set) var rules: [Exclusions.Rule] = []
    private let hostcall = HostcallReducer()
    private(set) var effectiveLimits = ModsLimits.defaults
    private var lastGood: Slot?
    private(set) var moduleEpoch = 0

    init(
        package: ModsPackage,
        helperURL: URL?,
        transportFactory: @escaping @MainActor (URL) -> any ModsTransport,
        limits: @escaping @MainActor () -> [String: Int],
    ) {
        self.package = package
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
            let values = try package.entry.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, values.fileSize == package.entrySize else {
                return (.failed, "The mod source changed after discovery.")
            }

            let capacity = package.manifest.frontend.entryLimit
            guard package.entrySize <= effective[capacity] else {
                return (.failed, "The mod source exceeds the \(capacity.key) bound.")
            }

            let data = try Data(contentsOf: package.entry)
            let bytes = [UInt8](data)
            guard bytes.count == package.entrySize else {
                return (.failed, "The mod source changed after discovery.")
            }

            let digest = ModsTransfer.digest(bytes)
            prepared = Slot(bytes: bytes, digest: digest, identity: Digest.hex(data))
        } catch {
            return (.failed, String(describing: error))
        }

        effectiveLimits = effective
        hostcall.setLimits(effective)
        hostcall.setDeclaredCapabilities(Set(package.manifest.capabilities.map(\.capability)))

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
                    "id": .text(package.manifest.id),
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
            frontend: package.manifest.frontend,
            totalBytes: slot.bytes.count,
            digest: slot.digest,
        )
        var frames: [(ModsFrameKind, [UInt8])] = [
            (.transferBegin, ModsCodec.emit(declaration.tree)),
        ]
        for chunk in ModsTransfer.chunks(slot.bytes) {
            guard ModsFrame.fits(chunk.count) else {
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
                    id: 0,
                    payload: package.manifest.tree(limits: limits.entries),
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
                fields: ["id": .text(package.manifest.id)],
                error: error,
            )
            return (false, String(describing: error))
        }
        guard loadResponse.status == .ok else {
            logFailure(loadResponse, method: ModsControl.load.rawValue)
            return (false, describe(loadResponse, fallback: "The helper did not load the mod."))
        }

        let rulesName = ModsABI.capability(.rules).name
        guard package.manifest.capabilities.contains(where: { $0.capability == rulesName }) else {
            rules = []
            return (true, nil)
        }

        let rulesResponse: ModsResponse
        do {
            rulesResponse = try await transport.request(
                ModsRequest(
                    capability: rulesName,
                    method: ModsABI.method(.rulesList).name,
                    id: 0,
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
            logLost("mods.call.transportMissing", method)
            return nil
        }

        let response: ModsResponse
        do {
            response = try await transport.request(
                makeRequest(id, payload: payload),
                deadline: deadline(in: effectiveLimits),
            )
        } catch {
            logLost("mods.call.transportFailed", method)
            return nil
        }

        if response.status != .ok {
            logFailure(response, method: method)
        }
        return response
    }

    func call<Answer: ModsTypedAnswer>(
        _ id: ModsMethodID,
        payload: ModsJSON?,
        as _: Answer.Type,
    ) async -> ModsAnswer<Answer>? {
        let method = ModsABI.method(id).name
        guard let transport else {
            logLost("mods.call.transportMissing", method)
            return nil
        }

        do {
            let answer = try await transport.request(
                makeRequest(id, payload: payload),
                as: Answer.self,
                deadline: deadline(in: effectiveLimits),
            )
            if answer.status != .ok {
                Log.shared.emit(
                    "mods.call.failed",
                    category: .mods,
                    level: .error,
                    message: answer.diagnostic ?? answer.status.rawValue,
                    fields: ["method": .text(method), "status": .text(answer.status.rawValue)],
                )
            }
            return answer
        } catch {
            logLost("mods.call.transportFailed", method)
            return nil
        }
    }

    private func makeRequest(_ id: ModsMethodID, payload: ModsJSON?) -> ModsRequest {
        ModsRequest(
            capability: ModsABI.capability(id.capability).name,
            method: ModsABI.method(id).name,
            id: 0,
            payload: payload,
        )
    }

    private func logLost(_ event: String, _ method: String) {
        Log.shared.emit(event, category: .mods, level: .error, fields: ["method": .text(method)])
    }

    private func describe(_ response: ModsResponse, fallback: String) -> String {
        let detail = response.diagnostic ?? fallback
        guard let origin = response.origin else { return detail }

        return "\(detail) (\(origin.source):\(origin.line):\(origin.column))"
    }

    private func logFailure(_ response: ModsResponse, method: String) {
        var fields: [String: FieldValue] = [
            "id": .text(package.manifest.id),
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
