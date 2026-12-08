public import ModsABI
import Backend
import Foundation
import ModsSDK
import Shared
import Substrate

public typealias ModsHostcallHandler = @Sendable (ModsRequest) async -> ModsResponse

public enum ModsHostcall {
    public static let unsupported: ModsHostcallHandler = { request in
        request.answer(.unsupported, diagnostic: "No hostcall handler is installed.")
    }
}

enum ModsListing {
    static func entry(_ listed: borrowing StdKitListedEntry, ordinal: Int) -> ModsSDK.Entry {
        ModsSDK.Entry(
            ordinal: ordinal,
            path: listed.name,
            name: listed.name.split(separator: "/").last.map(String.init) ?? listed.name,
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
        state.withLock { $0.limits = limits }
    }

    func setDeclaredCapabilities(_ names: Set<String>) {
        state.withLock { $0.declared = names }
    }

    func setArchive(_ access: ModsClient.ArchiveAccess?, entries: [StdKitListedEntry]) {
        state.withLock { state in
            state.logs = 0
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
            guard let ordinal = request.payload?["ordinal"]?.integerValue,
                  let index = Int(exactly: ordinal),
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
            guard let ordinal = payload?["ordinal"]?.integerValue,
                  let offset = payload?["offset"]?.integerValue,
                  let length = payload?["length"]?.integerValue,
                  let ordinal = Int(exactly: ordinal),
                  let offset = Int(exactly: offset),
                  let length = Int(exactly: length) else {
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
        switch result {
        case let .success(data):
            return request.answer(value: .object(["data": .string(data.base64EncodedString())]))

        case let .failure(error):
            return request.answer(ModsListing.status(of: error), diagnostic: error.errorDescription)
        }
    }
}
