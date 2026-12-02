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
                kSecUseDataProtectionKeychain: true,
                kSecAttrSynchronizable: false,
            ]
        }

        static func store(_ password: String, for id: TaskID, accessibility: KeychainAccessibility) {
            var passwordData = Data(password.utf8)
            var query = baseQuery(for: id)
            query[kSecValueData as CFString] = passwordData

            query[kSecAttrAccessible as CFString] = switch accessibility {
            case .afterFirstUnlock:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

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

public enum TaskCenterOutcome: Equatable, Sendable {
    case applied(TaskProgressSnapshot)
    case rejected(TaskCenterRejection)
}

public enum TaskCenterRejection: Equatable, Sendable {
    case unknownTask

    case terminal(TaskPhase)

    case noEdge(from: TaskPhase, event: TaskTransition.Event)

    case notActive

    case confirmationPending(TaskID)

    case noConfirmation

    case unsupportedKind
}

public enum TaskPhase: String, Equatable, CaseIterable, Sendable, Codable {
    case pending = "pending"
    case running = "running"
    case completed = "completed"
    case failed = "failed"
    case canceled = "canceled"

    case warning = "warning"
    case gated = "gated"

    case suspended = "suspended"

    case claimWaiting = "claimWaiting"

    private struct Descriptor {
        let isTerminal: Bool
        let carriesMessage: Bool
        let titleKey: String
        let symbol: String?
        let tone: TaskPhaseTone
        let isParked: Bool
    }

    private var descriptor: Descriptor {
        switch self {
        case .pending:
            Descriptor(isTerminal: false, carriesMessage: false, titleKey: "task.phase.pending", symbol: "clock", tone: .neutral, isParked: false)

        case .running:
            Descriptor(isTerminal: false, carriesMessage: false, titleKey: "queue.progress", symbol: nil, tone: .active, isParked: false)

        case .completed:
            Descriptor(isTerminal: true, carriesMessage: false, titleKey: "common.completed", symbol: "checkmark.circle.fill", tone: .success, isParked: false)

        case .failed:
            Descriptor(isTerminal: true, carriesMessage: true, titleKey: "task.phase.failed", symbol: "xmark.octagon.fill", tone: .failure, isParked: false)

        case .canceled:
            Descriptor(isTerminal: true, carriesMessage: false, titleKey: "task.phase.canceled", symbol: "slash.circle", tone: .neutral, isParked: false)

        case .warning:
            Descriptor(isTerminal: true, carriesMessage: true, titleKey: "task.phase.warning", symbol: "exclamationmark.triangle.fill", tone: .warning, isParked: false)

        case .gated:
            Descriptor(isTerminal: false, carriesMessage: false, titleKey: "task.phase.gated", symbol: "clock", tone: .neutral, isParked: false)

        case .suspended:
            Descriptor(isTerminal: false, carriesMessage: false, titleKey: "queue.phase.paused", symbol: "pause.circle.fill", tone: .neutral, isParked: true)

        case .claimWaiting:
            Descriptor(isTerminal: false, carriesMessage: false, titleKey: "queue.phase.waitingToResume", symbol: "arrow.clockwise.circle", tone: .neutral, isParked: true)
        }
    }

    public var isTerminal: Bool {
        descriptor.isTerminal
    }

    public var carriesMessage: Bool {
        descriptor.carriesMessage
    }

    public var titleKey: String {
        descriptor.titleKey
    }

    public var symbol: String? {
        descriptor.symbol
    }

    public var tone: TaskPhaseTone {
        descriptor.tone
    }

    public var isParked: Bool {
        descriptor.isParked
    }
}

public enum TaskPhaseTone: Equatable, Sendable {
    case neutral
    case active
    case success
    case warning
    case failure

    public var announcesCompletion: Bool {
        self == .success || self == .warning
    }
}

@MemberwiseInit
public struct ProgressSample: Equatable, Sendable {
    public var timestamp: ClockInstant
    public var date: Date
    public var bytesProcessed: UInt64
}

@MemberwiseInit
public struct ProgressReport: Equatable, Sendable {
    public var id: TaskID
    public var bytesProcessed: UInt64
    public var totalBytes: UInt64?
    public var date: Date
    public var sampleLimit: Int
    public var sampleWindow: Int
}

@MemberwiseInit
public struct TaskCompletion: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case completed
        case completedWithWarnings
        case failed
        case cancelled
    }

    public var status: Status

    public var destination: URL?

    public var warnings: [String] = []

    public var message: String?

    public var didSucceed: Bool {
        status == .completed || status == .completedWithWarnings
    }
}

@MemberwiseInit
public struct TaskProgressSnapshot: Equatable, Identifiable, Sendable {
    public var id: TaskID = .init(UUID())
    public var title: String
    public var phase: TaskPhase
    public var detail: String?
    public var destination: URL?
    public var bytesProcessed: UInt64 = 0
    public var totalBytes: UInt64?

    public var throughput: ByteRate?
    public var samples: [ProgressSample] = []
    public var isCancellable: Bool = true

    public var operation: ArchiveOperation?
    public var cancelConfirmationPending: Bool = false

    public var dictionaryContentBytes: UInt64?

    public var startedAt: Date?

    public var runStartedAt: ClockInstant?

    public var requiresCancellationConfirmation: Bool {
        operation?.kind.detectsFormat ?? false
    }

    public var isRunning: Bool {
        phase == .running
    }

    public var isTerminal: Bool {
        phase.isTerminal
    }

    public var isActive: Bool {
        phase == .running || phase == .suspended || phase == .claimWaiting
    }

    public var blocksTermination: Bool {
        phase == .running
    }

    public var isSuspendable: Bool {
        phase == .running && operation?.kind == .unarchive
    }

    public static func running(_ task: borrowing TaskRecord) -> Self {
        Self(
            id: task.id,
            title: task.title,
            phase: .running,
            detail: task.detail,
            operation: task.operation,
        )
    }

    public static func restored(_ task: borrowing TaskRecord) -> Self {
        Self(
            id: task.id,
            title: task.title,
            phase: .claimWaiting,
            detail: task.detail,
            bytesProcessed: task.bytesProcessed,
            totalBytes: task.totalBytes,
            operation: task.operation,
            startedAt: task.startedAt,
        )
    }

    var progress: ProgressValue {
        ProgressValue(processed: bytesProcessed, total: totalBytes)
    }

    public var fractionCompleted: Double? {
        progress.fraction
    }

    public var percentageText: String? {
        progress.percentageText
    }
}

public enum TaskPreview {
    public static func snapshot(
        for phase: TaskPhase,
        now: ClockInstant = ClockInstant(offset: .zero),
    ) -> TaskProgressSnapshot {
        switch phase {
        case .pending:
            TaskProgressSnapshot(title: "Create 7z", phase: .pending, detail: "Backup")

        case .running:
            TaskProgressSnapshot(
                title: "Extract zip",
                phase: .running,
                detail: "Fixture.zip",
                bytesProcessed: 42_000_000,
                totalBytes: 120_000_000,
                samples: [
                    ProgressSample(timestamp: now, date: Date(), bytesProcessed: 42_000_000),
                ],
            )

        case .completed:
            TaskProgressSnapshot(
                title: "Create 7z",
                phase: .completed,
                detail: "Backup.7z",
                bytesProcessed: 8_000_000,
                totalBytes: 8_000_000,
            )

        case .failed:
            TaskProgressSnapshot(
                title: "Compress tar",
                phase: .failed,
                detail: "Sources",
                bytesProcessed: 3_000_000,
                totalBytes: 9_000_000,
            )

        case .canceled:
            TaskProgressSnapshot(
                title: "Extract zip",
                phase: .canceled,
                detail: "Fixture.zip",
                bytesProcessed: 12_000_000,
                totalBytes: 120_000_000,
            )

        case .warning:
            TaskProgressSnapshot(
                title: "Extract zip",
                phase: .warning,
                detail: "\"mixed\" also names a directory; writing its bytes as \"mixed (conflict 1)\".",
                bytesProcessed: 42_000_000,
                totalBytes: 120_000_000,
                samples: [
                    ProgressSample(timestamp: now, date: Date(), bytesProcessed: 42_000_000),
                ],
            )

        case .gated:
            TaskProgressSnapshot(title: "Unarchive rar", phase: .gated, detail: "Locked.rar")

        case .suspended:
            TaskProgressSnapshot(
                title: "Extract zip",
                phase: .suspended,
                detail: "Fixture.zip",
                bytesProcessed: 42_000_000,
                totalBytes: 120_000_000,
                samples: [
                    ProgressSample(timestamp: now, date: Date(), bytesProcessed: 42_000_000),
                ],
            )

        case .claimWaiting:
            TaskProgressSnapshot(title: "Decompress gz", phase: .claimWaiting, detail: "Log.gz")
        }
    }

    public static func snapshots(now: ClockInstant = ClockInstant(offset: .zero)) -> [TaskProgressSnapshot] {
        [
            snapshot(for: .running, now: now),
            TaskProgressSnapshot(title: "Compress tar", phase: .running, detail: "Sources"),
            snapshot(for: .completed, now: now),
        ]
    }
}

public enum TaskEvent: CaseIterable, Equatable, Sendable {
    case complete
    case completeWithWarnings
    case fail
    case cancel
    case suspend
    case resume
}

@TransitionTable<TaskPhase, TaskEvent>
public enum TaskTransition {
    public typealias Event = TaskEvent

    // periphery:ignore
    struct Row {
        let phase: TaskPhase
        let event: Event
        let next: TaskPhase
    }

    // periphery:ignore
    static let rows: [Row] = [
        .init(phase: .running, event: .complete, next: .completed),
        .init(phase: .running, event: .completeWithWarnings, next: .warning),
        .init(phase: .running, event: .fail, next: .failed),
        .init(phase: .running, event: .cancel, next: .canceled),
        .init(phase: .running, event: .suspend, next: .suspended),

        .init(phase: .suspended, event: .complete, next: .completed),
        .init(phase: .suspended, event: .completeWithWarnings, next: .warning),
        .init(phase: .suspended, event: .fail, next: .failed),
        .init(phase: .suspended, event: .resume, next: .running),
        .init(phase: .suspended, event: .cancel, next: .canceled),

        .init(phase: .claimWaiting, event: .resume, next: .running),
        .init(phase: .claimWaiting, event: .cancel, next: .canceled),

        .init(phase: .pending, event: .resume, next: .running),
        .init(phase: .pending, event: .cancel, next: .canceled),

        .init(phase: .gated, event: .resume, next: .running),
        .init(phase: .gated, event: .cancel, next: .canceled),
    ]
}

extension TaskTransition {
    public static func nextPhase(for phase: TaskPhase, event: Event) -> TaskPhase? {
        next(for: phase, event: event)
    }
}
