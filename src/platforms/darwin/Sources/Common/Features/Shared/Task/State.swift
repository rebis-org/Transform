public import Backend
public import Foundation
import Macros
import Substrate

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

    public var fractionCompleted: Double? {
        ProgressFraction.value(processed: bytesProcessed, total: totalBytes)
    }

    public var percentageText: String? {
        guard let fractionCompleted else { return nil }

        let percentage = Int((fractionCompleted * 100).rounded())
        return "\(percentage)%"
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
            TaskProgressSnapshot(
                title: "Extract zip",
                phase: .running,
                detail: "Fixture.zip",
                bytesProcessed: 42_000_000,
                totalBytes: 120_000_000,
                samples: [
                    ProgressSample(timestamp: now, date: Date(), bytesProcessed: 42_000_000),
                ],
            ),
            TaskProgressSnapshot(
                title: "Compress tar",
                phase: .running,
                detail: "Sources",
            ),
            TaskProgressSnapshot(
                title: "Create 7z",
                phase: .completed,
                detail: "Backup.7z",
                bytesProcessed: 8_000_000,
                totalBytes: 8_000_000,
            ),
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
