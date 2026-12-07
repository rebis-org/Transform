public import Backend
public import Foundation
import Macros
import Substrate

#if canImport(Security)
    import Security
#endif

@MemberwiseInit
public struct TaskRecord: Codable, Equatable, Sendable {
    public var id: TaskID
    public var title: String

    public var operation: ArchiveOperation
    public var bytesProcessed: UInt64 = 0
    public var totalBytes: UInt64?
    public var detail: String?

    public var startedAt: Date?
}

extension TaskRecord {
    public func restoringPassword(_ password: String?) -> Self {
        guard let password, !password.isEmpty else { return self }

        var restored = self
        restored.operation = operation.restoringPassword(password)
        return restored
    }
}

@Client
public struct TaskSnapshotClient: Sendable {
    public var load: @Sendable () -> [TaskRecord] = { [] }
    public var save: @Sendable (_ tasks: [TaskRecord]) -> Void
    public var storePassword: @Sendable (_ password: String, _ id: TaskID) -> Void
    public var loadPassword: @Sendable (_ id: TaskID) -> String?
    public var deletePassword: @Sendable (_ id: TaskID) -> Void
}

extension TaskSnapshotClient {
    public static func live(accessibility: KeychainAccessibility) -> Self {
        TaskSnapshotClient(
            load: { TaskSnapshotFile.load() },
            save: { TaskSnapshotFile.save($0) },
            storePassword: { TaskPasswordKeychain.store($0, for: $1, accessibility: accessibility) },
            loadPassword: { TaskPasswordKeychain.load(for: $0) },
            deletePassword: { TaskPasswordKeychain.delete(for: $0) },
        )
    }
}

private enum TaskSnapshotFile {
    private static let fileName = "TaskSnapshots.json"

    private static let url: URL? = {
        let directory: URL? = if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppGroup.identifier,
        ) {
            container
                .appending(path: "Library", directoryHint: .isDirectory)
                .appending(path: "common.applicationSupport", directoryHint: .isDirectory)
        } else {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        }
        return directory?.appending(path: fileName, directoryHint: .notDirectory)
    }()

    static func load() -> [TaskRecord] {
        guard let url,
              let data = try? Data(contentsOf: url)
        else {
            return []
        }

        return TaskSnapshotCodec.decode(data)
    }

    static func save(_ tasks: [TaskRecord]) {
        guard let url else { return }

        if tasks.isEmpty {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
            } catch {
                Logs.emit(
                    "operations.snapshot.persistFailed",
                    category: .operations,
                    level: .error,
                    message: failure("remove the empty task snapshot"),
                    error: error,
                )
            }
            return
        }

        do {
            let data = try TaskSnapshotCodec.encode(tasks)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            Logs.emit(
                "operations.snapshot.persistFailed",
                category: .operations,
                level: .error,
                message: failure("persist task snapshots"),
                error: error,
            )
        }
    }
}

enum TaskSnapshotCodec {
    static let currentVersion = 1

    private struct Envelope: Codable {
        var version: Int
        var tasks: [TaskRecord]
    }

    private struct VersionHeader: Codable {
        var version: Int
    }

    struct Discard: Equatable, Sendable {
        let index: Int
        let id: TaskID?
        let codingPath: [String]
        let expected: String
        let found: String

        var fields: Fields {
            [
                "index": .integer(Int64(index)),
                "id": .text(id?.rawValue.uuidString ?? "unknown"),
                "path": .text(codingPath.isEmpty ? "$" : codingPath.joined(separator: ".")),
                "expected": .text(expected),
                "found": .text(found),
            ]
        }
    }

    private struct IDProbe: Decodable {
        let id: TaskID
    }

    private struct LenientTask: Decodable {
        let value: TaskRecord?
        let discard: Discard?

        init(from decoder: any Decoder) {
            let id = (try? IDProbe(from: decoder))?.id
            do {
                value = try TaskRecord(from: decoder)
                discard = nil
            } catch {
                value = nil
                discard = TaskSnapshotCodec.discard(for: error, id: id)
            }
        }
    }

    private struct LenientEnvelope: Decodable {
        var version: Int
        var tasks: [LenientTask]

        var repairable: Bool { version == TaskSnapshotCodec.currentVersion }
    }

    static func encode(_ tasks: [TaskRecord]) throws -> Data {
        try JSONEncoder().encode(Envelope(version: currentVersion, tasks: tasks))
    }

    static func decode(_ data: Data) -> [TaskRecord] {
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(VersionHeader.self, from: data),
           header.version > currentVersion {
            Logs.emit(
                "operations.snapshot.versionRefused",
                category: .operations,
                level: .error,
                message: "task snapshots: version \(header.version) ahead of \(currentVersion); leaving the file untouched",
                fields: [
                    "version": .integer(Int64(header.version)),
                    "supported": .integer(Int64(currentVersion)),
                ],
            )
            return []
        }
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            return envelope.version == currentVersion ? envelope.tasks : []
        }
        if let salvage = try? decoder.decode(LenientEnvelope.self, from: data) {
            return salvage.repairable ? repaired(salvage.tasks) : []
        }
        return []
    }

    private static func repaired(_ salvage: [LenientTask]) -> [TaskRecord] {
        let tasks = salvage.compactMap(\.value)
        let discards = salvage.compactMap(\.discard)
        for discard in discards {
            Logs.emit(
                "operations.snapshot.entryDiscarded",
                category: .operations,
                level: .warning,
                fields: discard.fields,
            )
        }
        if !discards.isEmpty {
            Logs.emit(
                "operations.snapshot.repaired",
                category: .operations,
                level: .notice,
                fields: [
                    "repaired": .integer(Int64(tasks.count)),
                    "discarded": .integer(Int64(discards.count)),
                ],
            )
        }
        return tasks
    }

    static func discard(for error: any Error, id: TaskID?) -> Discard {
        guard let decoding = error as? DecodingError else {
            return Discard(index: 0, id: id, codingPath: [], expected: "unknown", found: "unknown")
        }

        let context: DecodingError.Context
        let expected: String
        let found: String
        switch decoding {
        case let .typeMismatch(type, failure):
            (context, expected, found) = (failure, String(describing: type), Self.found(in: failure.debugDescription))

        case let .valueNotFound(type, failure):
            (context, expected, found) = (failure, String(describing: type), "null")

        case let .keyNotFound(key, failure):
            (context, expected, found) = (failure, key.stringValue, "missing")

        case let .dataCorrupted(failure):
            (context, expected, found) = (failure, "value", "corrupted")

        @unknown default:
            (context, expected, found) = (
                DecodingError.Context(codingPath: [], debugDescription: ""),
                "unknown",
                "unknown",
            )
        }

        let index = context.codingPath.first { $0.intValue != nil }?.intValue ?? 0
        return Discard(
            index: index,
            id: id,
            codingPath: context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue },
            expected: expected,
            found: found,
        )
    }

    private static func found(in description: String) -> String {
        let marker = "but found "
        guard let range = description.range(of: marker) else { return "unknown" }

        let words = description[range.upperBound...].split(separator: " ")
        guard let head = words.first else { return "unknown" }

        let candidate = head == "a" || head == "an" ? words.dropFirst().first : head
        guard let candidate, candidate.allSatisfy(\.isLetter) else { return "unknown" }

        return String(candidate)
    }
}

#if canImport(Security)
    private enum TaskPasswordKeychain {
        private static let service = "dev.rebis.transform.task.snapshot"

        private static func baseQuery(for id: TaskID) -> [CFString: Any] {
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: id.rawValue.uuidString,
            ]
        }

        static func store(_ password: String, for id: TaskID, accessibility: KeychainAccessibility) {
            var passwordData = Data(password.utf8)
            var query = baseQuery(for: id)
            query[kSecValueData as CFString] = passwordData

            query[kSecAttrAccessible as CFString] = switch accessibility {
            case .afterFirstUnlock:
                kSecAttrAccessibleAfterFirstUnlock

            case .whenUnlockedThisDeviceOnly:
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            defer {
                query[kSecValueData as CFString] = nil
                passwordData.zeroize()
            }

            SecItemDelete(baseQuery(for: id) as CFDictionary)
            let status = SecItemAdd(query as CFDictionary, nil)
            if status != errSecSuccess {
                Logs.emit(
                    "operations.snapshot.passwordStoreFailed",
                    category: .operations,
                    level: .warning,
                    message: "Keychain refused the task password; the task cannot resume with it.",
                    fields: ["task": .text(id.rawValue.uuidString), "status": .integer(Int64(status))],
                )
            }
        }

        static func load(for id: TaskID) -> String? {
            var query = baseQuery(for: id)
            query[kSecReturnData as CFString] = true
            query[kSecMatchLimit as CFString] = kSecMatchLimitOne

            var item: CFTypeRef?
            let status = unsafe SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, var data = item as? Data
            else {
                if status != errSecItemNotFound {
                    Logs.emit(
                        "operations.snapshot.passwordLoadFailed",
                        category: .operations,
                        level: .warning,
                        message: "Keychain read for the task password failed.",
                        fields: ["task": .text(id.rawValue.uuidString), "status": .integer(Int64(status))],
                    )
                }
                return nil
            }

            defer { data.zeroize() }

            return String(bytes: data, encoding: .utf8)
        }

        static func delete(for id: TaskID) {
            let status = SecItemDelete(baseQuery(for: id) as CFDictionary)
            if status != errSecSuccess, status != errSecItemNotFound {
                Logs.emit(
                    "operations.snapshot.passwordDeleteFailed",
                    category: .operations,
                    level: .warning,
                    fields: ["task": .text(id.rawValue.uuidString), "status": .integer(Int64(status))],
                )
            }
        }
    }
#else
    private enum TaskPasswordKeychain {
        static func store(_: String, for _: TaskID) {}
        static func load(for _: TaskID) -> String? { nil }
        static func delete(for _: TaskID) {}
    }
#endif
