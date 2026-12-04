public import Foundation
import Dx
import Macros
import Substrate
import SwiftProtobuf

private let exitMarkerPath = Locked<String?>(nil)
private let trapInstalled = Locked(false)

private func writeExitMarker() {
    guard let path = exitMarkerPath.withLock({ $0 }) else { return }

    FileManager.default.createFile(atPath: path, contents: nil)
}

public final class MemoryRecorder: Sendable {
    @MemberwiseInit
    public struct Configuration: Sendable {
        public var role: ProcessRole
        public var isEnabled: Bool
        public var context: (@Sendable () -> [String: Int64])?
    }

    public static let shared = MemoryRecorder()

    private static let idleInterval: TimeInterval = 60
    private static let denseInterval: TimeInterval = 1
    private static let denseWindow: TimeInterval = 120

    private struct State: Sendable {
        var isInstalled = false
        var writer: MemoryDraftWriter?
        var task: Task<Void, Never>?
        var watcher: MemoryPressureWatcher?
        var lastState: MemoryPressureState = .normal
        var denseUntil: Date = .distantPast
        var context: (@Sendable () -> [String: Int64])?
    }

    private struct Taken {
        let writer: MemoryDraftWriter
        let task: Task<Void, Never>?
        let watcher: MemoryPressureWatcher?
    }

    private let state = Locked(State())

    private init() {}

    public func install(_ configuration: Configuration) {
        guard configuration.isEnabled else {
            uninstall()
            return
        }

        let claimed = state.withLock { state in
            guard !state.isInstalled else { return false }

            state.isInstalled = true
            return true
        }
        guard claimed else { return }

        let startedAt = Date()
        let writer: MemoryDraftWriter
        do {
            writer = try MemoryDraftWriter.create(
                role: configuration.role.memoryRole,
                startedAt: startedAt,
            )
        } catch {
            state.withLock { $0.isInstalled = false }
            Logs.emit(
                "diagnostics.memoryReports.unavailable",
                category: .diagnostics,
                level: .error,
                message: "The memory draft could not be created; memory reports stay disabled",
                error: error,
            )
            return
        }

        writer.append(MemoryEventRecord.start(at: startedAt))
        let initial = MemorySampler.sample(budget: MemoryBudget())
        if let initial {
            writer.append(MemoryTimelineRow(sample: initial))
        }

        let watcher = MemoryPressureWatcher { [weak self] level in
            self?.recordPressure(level)
        }
        let task = OwnedTask.run { [weak self] in
            await self?.run()
        }
        let published = state.withLock { state -> Bool in
            guard state.isInstalled else { return false }

            state.writer = writer
            state.context = configuration.context
            state.lastState = initial?.state ?? .normal
            state.watcher = watcher
            state.task = task
            return true
        }
        guard published else {
            task.cancel()
            watcher.cancel()
            writer.close()
            MemoryDraftStore.discard(writer.directory)
            return
        }

        Self.armExitTrap(for: writer.directory)

        Logs.emit(
            "diagnostics.memoryReports.installed",
            category: .diagnostics,
            level: .debug,
            fields: ["role": .text(configuration.role.label)],
        )
    }

    public func uninstall() {
        guard let taken = take() else { return }

        taken.writer.close()
        MemoryDraftStore.discard(taken.writer.directory)
    }

    public func markCleanExit() {
        guard let taken = take() else { return }

        taken.writer.append(MemoryEventRecord.clean(at: Date()))
        MemoryDraftStore.markClean(taken.writer.directory)
        taken.writer.close()
    }

    private func run() async {
        while !Task.isCancelled {
            let interval = state.withLock {
                $0.denseUntil > Date() ? Self.denseInterval : Self.idleInterval
            }
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            tick()
        }
    }

    private func tick() {
        let (writer, previousState) = state.withLock { ($0.writer, $0.lastState) }
        guard let writer, let sample = MemorySampler.sample(budget: MemoryBudget()) else { return }

        writer.append(MemoryTimelineRow(sample: sample))

        if sample.state != previousState {
            writer.append(
                sample.state == .triggered
                    ? MemoryEventRecord.trigger(
                        at: Date(),
                        state: sample.state.protobuf,
                        use: MemoryUse(sample: sample),
                    )
                    : MemoryEventRecord.snapshot(
                        at: Date(),
                        state: sample.state.protobuf,
                        use: MemoryUse(sample: sample),
                    ),
            )
            let context = state.withLock { $0.context }?()
            if sample.state == .triggered, let context {
                writer.writeContext(context)
            }
        }

        state.withLock { state in
            state.lastState = sample.state
            if sample.state != .normal {
                state.denseUntil = Date().addingTimeInterval(Self.denseWindow)
            }
        }
    }

    private func recordPressure(_ level: MemoryPressureWatcher.Level) {
        guard let sample = MemorySampler.sample(budget: MemoryBudget()),
              let writer = state.withLock({ $0.writer })
        else { return }

        writer.append(
            MemoryEventRecord.pressure(
                at: Date(),
                level: level == .critical ? .critical : .warning,
                use: MemoryUse(sample: sample),
            ),
        )

        if level == .critical, let context = state.withLock({ $0.context })?() {
            writer.writeContext(context)
        }

        state.withLock { state in
            state.denseUntil = Date().addingTimeInterval(Self.denseWindow)
        }
    }

    private func take() -> Taken? {
        let taken = state.withLock { state -> Taken? in
            state.isInstalled = false
            guard let writer = state.writer else { return nil }

            let taken = Taken(writer: writer, task: state.task, watcher: state.watcher)
            state.writer = nil
            state.task = nil
            state.watcher = nil
            return taken
        }
        guard let taken else { return nil }

        taken.task?.cancel()
        taken.watcher?.cancel()
        exitMarkerPath.withLock { $0 = nil }
        return taken
    }

    private static func armExitTrap(for directory: URL) {
        let path = PresenceMarker.cleanExit(in: directory).url.path
        exitMarkerPath.withLock { $0 = path }

        let first = trapInstalled.withLock { installed -> Bool in
            guard !installed else { return false }

            installed = true
            return true
        }
        guard first else { return }

        atexit(writeExitMarker)
    }
}

extension MemoryRecorder {
    @discardableResult
    static func promoteDrafts(
        currentBuild: String,
        attributions: [TerminationAttribution],
    ) -> [URL] {
        var promoted: [URL] = []

        for draft in MemoryDraftStore.drafts() {
            guard let snapshot = MemoryDraftStore.snapshot(at: draft) else {
                MemoryDraftStore.discard(draft)
                continue
            }

            let metadata = snapshot.metadata
            if metadata.process.hasPid,
               MemoryPromotionRule.isInFlight(
                   pid: metadata.process.pid,
                   startedAt: metadata.startedAt.date,
                   now: Date(),
                   isAlive: kill(metadata.process.pid, 0) == 0,
               ) {
                continue
            }

            let end = snapshot.stats.lastSampleAt ?? Date()
            let match = attribution(
                for: metadata,
                endedAt: end,
                among: attributions,
            )
            let facts = MemoryDraftStore.facts(
                of: snapshot,
                currentBuild: currentBuild,
                hasTerminationEvidence: match != nil,
            )

            switch MemoryPromotionRule.decision(for: facts) {
            case let .discard(reason):
                MemoryDraftStore.discard(draft)
                Logs.emit(
                    "diagnostics.memoryReports.discarded",
                    category: .diagnostics,
                    level: .debug,
                    fields: [
                        "reason": .text(reason.rawValue),
                        "samples": .integer(Int64(facts.sampleCount)),
                    ],
                )

            case let .promote(cause):
                if let url = MemoryDraftStore.promote(snapshot, cause: cause, attribution: match) {
                    promoted.append(url)
                    Logs.emit(
                        "diagnostics.memoryReports.promoted",
                        category: .diagnostics,
                        level: .notice,
                        fields: ["cause": .text(cause.label)],
                    )
                } else {
                    Logs.emit(
                        "diagnostics.memoryReports.promotionFailed",
                        category: .diagnostics,
                        level: .error,
                        fields: ["draft": .text(draft.lastPathComponent)],
                    )
                }
            }
        }
        return promoted
    }

    private static func attribution(
        for metadata: MemoryDraft,
        endedAt: Date,
        among attributions: [TerminationAttribution],
    ) -> TerminationAttribution? {
        let window: TimeInterval = 10 * 60
        return attributions
            .filter { attribution in
                guard attribution.bundleID == nil
                    || attribution.bundleID == metadata.process.bundleID
                else { return false }

                return abs(attribution.date.timeIntervalSince(endedAt)) <= window
            }
            .min { abs($0.date.timeIntervalSince(endedAt)) < abs($1.date.timeIntervalSince(endedAt)) }
    }
}
