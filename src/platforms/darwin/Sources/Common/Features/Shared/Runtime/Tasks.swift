public import Backend
public import Observation
import Foundation
import Substrate

@Observable
@MainActor
public final class TaskCenter {
    public private(set) var cancelConfirmation: TaskID?

    public internal(set) var tasks: KeyedArray<TaskProgressSnapshot> = KeyedArray()

    public var runningTasks: KeyedArray<TaskProgressSnapshot> {
        KeyedArray(uniqueElements: tasks.filter(\.isRunning))
    }

    public var activeTasks: KeyedArray<TaskProgressSnapshot> {
        KeyedArray(uniqueElements: tasks.filter(\.isActive))
    }

    public var allowsTermination: Bool {
        tasks.allSatisfy { !$0.blocksTermination }
    }

    let settings: AppSettingsModel
    let clock: ClockClient
    let limits: Limits
    private let backend: ArchiveBackendClient
    let stateReport: Telemetry
    let pauseGate: PauseGateClient
    let snapshots: TaskSnapshotClient
    let notification: NotificationClient
    let workspace: WorkspaceClient

    let registry = TaskRegistry<RegistryKey>()
    private let transitions = TransitionTable<TaskPhase, TaskTransition.Event> { phase, event in
        TaskTransition.next(for: phase, event: event)
    }

    public enum RegistryKey: Hashable, Sendable {
        case worker(TaskID)
        case sideEffect(TaskID)
        case termination
    }

    public init(
        settings: AppSettingsModel,
        clock: ClockClient = .liveValue,
        limits: Limits = .liveValue,
        backend: ArchiveBackendClient = .liveValue,
        stateReport: Telemetry = .liveValue,
        pauseGate: PauseGateClient = .liveValue,
        snapshots: TaskSnapshotClient? = nil,
        notification: NotificationClient = .liveValue,
        workspace: WorkspaceClient = .liveValue,
    ) {
        self.settings = settings
        self.clock = clock
        self.limits = limits
        self.backend = backend
        self.stateReport = stateReport
        self.pauseGate = pauseGate

        self.snapshots = snapshots ?? .live(accessibility: settings.security.value.taskPasswords)
        self.notification = notification
        self.workspace = workspace
    }

    @discardableResult
    public func run(_ task: borrowing TaskRecord) -> TaskCenterOutcome {
        if let existing = tasks[id: task.id], existing.isTerminal {
            return .rejected(.terminal(existing.phase))
        }

        var snapshot = TaskProgressSnapshot.running(task)

        snapshot.startedAt = Date()

        snapshot.runStartedAt = clock.now()
        tasks[id: snapshot.id] = snapshot
        Logs.emit(
            "operations.task.launched",
            category: .operations,
            fields: [
                "task": .text(task.id.rawValue.uuidString),
                "kind": .text(task.operation.kind.rawValue),
            ],
        )
        launchWorker(task)
        persistUnfinished()
        return .applied(tasks[id: snapshot.id] ?? snapshot)
    }

    private var completions: [TaskID: TaskCompletion] = [:]
    private var completionWaiters: [TaskID: [UUID: CheckedContinuation<TaskCompletion?, Never>]] = [:]

    public func completion(of id: TaskID) async -> TaskCompletion? {
        if let completion = completions[id] { return completion }
        guard tasks[id: id] != nil else { return nil }

        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<TaskCompletion?, Never>) in
                if let completion = completions[id] {
                    continuation.resume(returning: completion)
                    return
                }
                completionWaiters[id, default: [:]][token] = continuation
            }
        } onCancel: {
            FireAndForget.run { [weak self] in
                await self?.abandonCompletion(id: id, token: token)
            }
        }
    }

    private func publish(_ completion: TaskCompletion, for id: TaskID) {
        completions[id] = completion
        resumeWaiters(id, with: completion)
    }

    private func resumeWaiters(_ id: TaskID, with completion: TaskCompletion?) {
        let waiters = completionWaiters.removeValue(forKey: id) ?? [:]
        for waiter in waiters.values {
            waiter.resume(returning: completion)
        }
    }

    private func abandonCompletion(id: TaskID, token: UUID) {
        guard let waiter = completionWaiters[id]?.removeValue(forKey: token) else { return }

        waiter.resume(returning: nil)
        if completionWaiters[id]?.isEmpty == true {
            completionWaiters[id] = nil
        }
    }

    func forget(_ id: TaskID) {
        completions[id] = nil
        resumeWaiters(id, with: nil)
    }

    public func restorePersisted() {
        let persisted = snapshots.load()
        guard !persisted.isEmpty else { return }

        var restored: [TaskID] = []
        for task in persisted where tasks[id: task.id] == nil {
            let snapshot = TaskProgressSnapshot.restored(task)
            tasks[id: snapshot.id] = snapshot
            restored.append(task.id)
        }
        evict()

        Logs.emit(
            "operations.task.restored",
            category: .operations,
            fields: ["count": .integer(Int64(restored.count))],
        )

        guard settings.tasks.suspendedRecovery == .autoResume else { return }

        for id in restored {
            resume(id: id)
        }
    }

    public func track(_ snapshot: consuming TaskProgressSnapshot) {
        var snapshot = snapshot
        if snapshot.startedAt == nil {
            snapshot.startedAt = Date()
        }
        tasks[id: snapshot.id] = snapshot
        evict()
    }

    @discardableResult
    public func suspend(id: TaskID) -> TaskCenterOutcome {
        guard let snapshot = tasks[id: id] else { return .rejected(.unknownTask) }
        guard snapshot.operation?.kind == .unarchive else { return .rejected(.unsupportedKind) }
        guard let next = transitions.next(for: snapshot.phase, event: .suspend), next == .suspended else {
            return .rejected(.noEdge(from: snapshot.phase, event: .suspend))
        }

        tasks[id: id]?.phase = .suspended
        tasks[id: id]?.cancelConfirmationPending = false
        clearConfirmation(id)
        Logs.emit(
            "operations.task.suspended",
            category: .operations,
            level: .debug,
            fields: ["task": .text(id.rawValue.uuidString)],
        )
        registry.spawn(.sideEffect(id), priority: .utility) { [pauseGate] in
            await pauseGate.pause(id)
        }
        persistUnfinished()
        return .applied(tasks[id: id] ?? snapshot)
    }

    @discardableResult
    public func resume(id: TaskID) -> TaskCenterOutcome {
        guard let snapshot = tasks[id: id] else { return .rejected(.unknownTask) }

        switch snapshot.phase {
        case .suspended:
            let next = transitions.require(for: snapshot.phase, event: .resume)
            guard next == .running else { return .rejected(.noEdge(from: snapshot.phase, event: .resume)) }

            tasks[id: id]?.phase = .running
            tasks[id: id]?.cancelConfirmationPending = false
            clearConfirmation(id)
            Logs.emit(
                "operations.task.resumed",
                category: .operations,
                level: .debug,
                fields: ["task": .text(id.rawValue.uuidString), "inPlace": .flag(true)],
            )
            registry.spawn(.sideEffect(id), priority: .utility) { [pauseGate] in
                await pauseGate.resume(id)
            }
            persistUnfinished()
            return .applied(tasks[id: id] ?? snapshot)

        case .claimWaiting:
            guard let operation = snapshot.operation,
                  transitions.next(for: snapshot.phase, event: .resume) == .running
            else { return .rejected(.noEdge(from: snapshot.phase, event: .resume)) }

            tasks[id: id]?.phase = .running

            tasks[id: id]?.runStartedAt = clock.now()
            tasks[id: id]?.cancelConfirmationPending = false
            clearConfirmation(id)
            Logs.emit(
                "operations.task.resumed",
                category: .operations,
                level: .debug,
                fields: ["task": .text(id.rawValue.uuidString), "inPlace": .flag(false)],
            )

            let base = TaskRecord(
                id: id,
                title: snapshot.title,
                operation: operation,
                detail: snapshot.detail ?? snapshot.title,
            )
            let snapshots = snapshots
            registry.spawn(.sideEffect(id), priority: .utility) { [weak self] in
                let password = snapshots.loadPassword(id)
                await self?.run(base.restoringPassword(password))
            }
            return .applied(tasks[id: id] ?? snapshot)

        default:
            return .rejected(.noEdge(from: snapshot.phase, event: .resume))
        }
    }

    @discardableResult
    public func requestCancel(id: TaskID) -> TaskCenterOutcome {
        guard let snapshot = tasks[id: id] else { return .rejected(.unknownTask) }
        guard snapshot.isActive else { return .rejected(.notActive) }
        guard !snapshot.cancelConfirmationPending else {
            return .rejected(.noEdge(from: snapshot.phase, event: .cancel))
        }
        guard requiresConfirmation(snapshot) else {
            applyCancel(id: id)
            return applied(id: id)
        }
        guard let up = cancelConfirmation else {
            tasks[id: id]?.cancelConfirmationPending = true
            cancelConfirmation = id
            return applied(id: id)
        }

        return .rejected(.confirmationPending(up))
    }

    @discardableResult
    public func confirmCancel(id: TaskID) -> TaskCenterOutcome {
        guard cancelConfirmation == id else { return .rejected(.noConfirmation) }

        cancelNow(id: id)
        return applied(id: id)
    }

    public func dismissCancelConfirmation() {
        cancelConfirmation = nil
        let clearedIDs = tasks.filter(\.cancelConfirmationPending).map(\.id)
        for id in clearedIDs {
            tasks[id: id]?.cancelConfirmationPending = false
        }
    }

    public func cancelForTermination(
        timeout: Duration = .seconds(5),
        onDrained: @MainActor @escaping () -> Void,
    ) {
        let ids = tasks.filter(\.isActive).map(\.id)

        let workers = ids.compactMap { registry.worker(.worker($0)) }
        for id in ids {
            cancelNow(id: id)
        }

        registry.spawn(.termination, priority: .utility) {
            Self.awaitCompletion(of: workers, timeout: timeout)
            await MainActor.run {
                onDrained()
            }
        }
    }

    nonisolated private static func awaitCompletion(
        of workers: [Task<Void, Never>],
        timeout: Duration,
    ) {
        guard !workers.isEmpty else { return }

        let remaining = Locked(workers.count)
        let drained = BlockingGate()
        for worker in workers {
            FireAndForget.run(priority: .utility) {
                _ = await worker.value
                let finished = remaining.withLock { count -> Bool in
                    count -= 1
                    return count == 0
                }
                if finished {
                    drained.signal()
                }
            }
        }
        let deadline = Date().addingTimeInterval(timeout.secondsValue)
        while remaining.withLock({ $0 }) > 0, drained.wait(until: deadline) {}
    }

    public func remove(id: TaskID) {
        if let snapshot = tasks[id: id], snapshot.isActive {
            applyCancel(id: id)
        }
        removeRows([id])
        discardGates([id])
        persistUnfinished()
    }

    public func clearHistory() {
        let removed = tasks.filter(\.isTerminal).map(\.id)
        removeRows(removed)
        discardGates(removed)
        persistUnfinished()
    }

    func removeRows(_ ids: [TaskID]) {
        for id in ids {
            snapshots.deletePassword(id)
            tasks.remove(id: id)
            forget(id)
        }
    }

    func discardGates(_ ids: [TaskID]) {
        guard !ids.isEmpty else { return }

        let pauseGate = pauseGate
        registry.spawn(.sideEffect(TaskID(UUID())), priority: .utility) {
            for id in ids {
                await pauseGate.discard(id)
            }
        }
    }

    private func settle(
        _ id: TaskID,
        event: TaskEvent,
        _ mutate: (inout TaskProgressSnapshot) -> Void = { _ in },
    ) -> TaskProgressSnapshot? {
        guard var snapshot = tasks[id: id],
              let next = transitions.next(for: snapshot.phase, event: event)
        else { return nil }

        snapshot.phase = next
        snapshot.cancelConfirmationPending = false
        clearConfirmation(id)
        mutate(&snapshot)
        snapshot.throughput = meanRate(of: snapshot, endingAt: clock.now())
        tasks[id: id] = snapshot
        return snapshot
    }

    func progress(_ report: ProgressReport) {
        guard var snapshot = tasks[id: report.id],
              snapshot.phase == .running
        else { return }

        snapshot.bytesProcessed = report.bytesProcessed
        snapshot.totalBytes = report.totalBytes ?? snapshot.totalBytes
        let now = clock.now()
        snapshot.samples.append(ProgressSample(timestamp: now, date: report.date, bytesProcessed: report.bytesProcessed))

        snapshot.samples = Array(snapshot.samples.suffix(Throughput.bound(report.sampleLimit)))
        snapshot.throughput = Throughput.rate(
            for: snapshot.samples,
            window: Throughput.bound(report.sampleWindow),
        )
        tasks[id: report.id] = snapshot
    }

    func workerCompleted(_ id: TaskID, output: ArchiveOperationOutput) {
        let hasWarnings = !output.warnings.isEmpty

        guard let updated = settle(id, event: hasWarnings ? .completeWithWarnings : .complete, { snapshot in
            snapshot.destination = output.destination
            snapshot.detail = hasWarnings ? output.warnings.joined(separator: "\n") : output.destination.fileSystemPath
            snapshot.dictionaryContentBytes = output.dictionaryContentBytes
            if let totalBytes = snapshot.totalBytes, totalBytes > 0 {
                snapshot.bytesProcessed = totalBytes
            }
        }) else { return }

        publish(TaskCompletion(
            status: hasWarnings ? .completedWithWarnings : .completed,
            destination: output.destination,
            warnings: output.warnings,
        ), for: id)
        evict()
        persistUnfinished()
        if hasWarnings {
            completionEffects(
                snapshot: updated,
                output: output,
                notificationTitle: "notification.taskWarning",
                stateReportPhase: "warning",
            )
        } else {
            completionEffects(snapshot: updated, output: output)
        }
    }

    func workerFailed(_ id: TaskID, message: String) {
        guard let updated = settle(id, event: .fail, { $0.detail = message }) else { return }

        publish(TaskCompletion(status: .failed, message: message), for: id)
        evict()
        persistUnfinished()
        failureEffects(snapshot: updated)
    }

    private func launchWorker(_ task: TaskRecord) {
        let backend = backend
        let stateReport = stateReport
        let clock = clock
        let gate = pauseGate.makeGate(task.id)
        let stable = Self.terminalStable(for: task.operation)
        let taskID = task.id
        let title = task.title
        let kind = task.operation.kind.rawValue
        let execution = settings.execution.value
        registry.spawn(.worker(taskID), priority: .utility) { [weak self] in
            await stateReport.report(Telemetry.Report(
                label: "operation",
                stable: stable,
                volatile: Telemetry.Volatile(phase: "running"),
            ))
            let progress = OperationRunner.run(
                task.operation,
                execution: execution,
                backend: backend,
                clock: clock,
                pauseGate: gate,
            )
            let sampleLimit = execution.throughputMaxSamples
            let sampleWindow = execution.throughputSampleWindow
            let started = ContinuousClock.now
            let moved = Locked(UInt64(0))

            let close: @Sendable (AccountOutcome) -> Void = { outcome in
                Log.shared.ledger.close(OperationAccount(
                    id: taskID.rawValue.uuidString,
                    name: kind,
                    seconds: (ContinuousClock.now - started).secondsValue,
                    bytes: Int64(clamping: moved.withLock { $0 }),
                    outcome: outcome,
                ))
            }
            do {
                let output = try await Logs.withSpan("operations.run", category: .operations) { _ in
                    for await report in progress {
                        moved.withLock { $0 = report.bytesProcessed }
                        await stateReport.updateVolatile(Telemetry.Volatile(
                            phase: "running",
                            progress: ProgressFraction.value(processed: report.bytesProcessed, total: report.totalBytes),
                        ))
                        await self?.progress(ProgressReport(
                            id: taskID,
                            bytesProcessed: report.bytesProcessed,
                            totalBytes: report.totalBytes,
                            date: Date(),
                            sampleLimit: sampleLimit,
                            sampleWindow: sampleWindow,
                        ))
                    }
                    return try await progress.result.value
                }
                close(.ok)
                Logs.emit(
                    "operations.task.completed",
                    category: .operations,
                    fields: [
                        "task": .text(taskID.rawValue.uuidString),
                        "kind": .text(kind),
                        "bytes": .integer(Int64(clamping: moved.withLock { $0 })),
                    ],
                )
                await self?.workerCompleted(taskID, output: output)
            } catch is CancellationError {
                close(.cancelled)
                Logs.emit(
                    "operations.task.cancelled",
                    category: .operations,
                    fields: ["task": .text(taskID.rawValue.uuidString), "kind": .text(kind)],
                )

                let cancelled = Telemetry.Report(
                    label: nil,
                    stable: stable,
                    volatile: Telemetry.Volatile(phase: "cancelled"),
                )
                if #available(macOS 27.0, iOS 27.0, *) {
                    try? await withTaskCancellationShield {
                        await stateReport.report(cancelled)
                    }
                } else {
                    await stateReport.report(cancelled)
                }
            } catch {
                close(.failed)
                Logs.emit(
                    "operations.task.failed",
                    category: .operations,
                    level: .error,
                    message: failure("complete operation", title),
                    fields: [
                        "task": .text(taskID.rawValue.uuidString),
                        "kind": .text(kind),
                    ],
                    error: error,
                )
                await self?.workerFailed(taskID, message: error.localizedDescription)
            }
        }
    }

    private func requiresConfirmation(_ snapshot: TaskProgressSnapshot) -> Bool {
        guard snapshot.requiresCancellationConfirmation else { return false }

        switch snapshot.phase {
        case .running:
            return true

        case .claimWaiting, .suspended:
            return settings.tasks.suspendedCancelConfirmation == .followRunning

        default:
            return false
        }
    }

    private func clearConfirmation(_ id: TaskID) {
        if cancelConfirmation == id {
            cancelConfirmation = nil
        }
    }

    private func cancelNow(id: TaskID) {
        cancelConfirmation = nil
        tasks[id: id]?.cancelConfirmationPending = false
        applyCancel(id: id)
    }

    private func applyCancel(id: TaskID) {
        guard settle(id, event: .cancel) != nil else { return }

        publish(TaskCompletion(status: .cancelled), for: id)

        registry.cancel(.worker(id))
        registry.spawn(.sideEffect(id), priority: .utility) { [pauseGate] in
            await pauseGate.resume(id)
            await pauseGate.discard(id)
        }
        evict()
        persistUnfinished()
    }

    private func meanRate(of snapshot: TaskProgressSnapshot, endingAt end: ClockInstant) -> ByteRate? {
        guard let began = snapshot.runStartedAt, snapshot.bytesProcessed > 0 else { return nil }

        let seconds = began.duration(to: end).secondsValue

        guard seconds >= 1 else { return nil }

        return ByteRate(bytesPerSecond: Double(snapshot.bytesProcessed) / seconds)
    }

    private func applied(id: TaskID) -> TaskCenterOutcome {
        guard let snapshot = tasks[id: id] else { return .rejected(.unknownTask) }

        return .applied(snapshot)
    }

    static func terminalStable(for operation: ArchiveOperation) -> Telemetry.Stable {
        Telemetry.Stable(kind: operation.kind.rawValue, format: operation.format.rawValue)
    }

    static func terminalNotification(
        for snapshot: TaskProgressSnapshot,
        operation: ArchiveOperation,
        title: String,
        body: String,
        outputURL: URL? = nil,
    ) -> TaskNotification {
        TaskNotification(
            taskID: snapshot.id,
            title: title,
            body: body,
            threadIdentifier: operation.sourceURL?.lastPathComponent,
            outputURL: outputURL,
        )
    }
}
