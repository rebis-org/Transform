import Foundation
import os

@unsafe @preconcurrency import StdK
import Substrate

enum WorkLane: Sendable {
    case interface
    case batch
}

struct Job: Sendable {
    let lane: WorkLane
    let quality: QualityOfService
    let work: @Sendable () -> Void
}

struct JobQueue: Sendable {
    private struct State: Sendable {
        var jobs: [Job] = []
        var runningBatch = 0
    }

    private let state = Locked(State())

    func push(lane: WorkLane, quality: QualityOfService, work: @escaping @Sendable () -> Void) {
        state.withLock { $0.jobs.append(Job(lane: lane, quality: quality, work: work)) }
    }

    func take(batchLimit: Int) -> Job? {
        state.withLock { state in
            if let index = state.jobs.firstIndex(where: { $0.lane == .interface }) {
                return state.jobs.remove(at: index)
            }
            guard state.runningBatch < batchLimit, !state.jobs.isEmpty else { return nil }

            state.runningBatch += 1
            return state.jobs.removeFirst()
        }
    }

    func finish(_ job: Job) -> Bool {
        guard job.lane == .batch else { return false }

        state.withLock { $0.runningBatch -= 1 }
        return true
    }
}

@unsafe
final class SinkBox: Sendable {
    nonisolated(unsafe) let buffer: UnsafeMutableBufferPointer<UInt8>

    init(_ buffer: UnsafeMutableBufferPointer<UInt8>) {
        unsafe self.buffer = buffer
    }
}

@unsafe
final class NodeChainBox: Sendable {
    nonisolated(unsafe) let head: StdKitNodeRef?

    init(_ head: StdKitNodeRef?) {
        unsafe self.head = head
    }
}

private final class ResultBox<T: Sendable, E: Error>: Sendable {
    private let gate = BlockingGate()
    private let result = Locked<Result<T, E>?>(nil)

    func fulfill(_ value: Result<T, E>) {
        result.withLock { $0 = value }
        gate.signal()
    }

    func wait() throws(E) -> T {
        gate.wait()
        let value = result.withLock { state -> Result<T, E>? in
            let value = state
            state = nil
            return value
        }

        guard let value else {
            preconditionFailure("StdK worker finished without fulfilling its result.")
        }

        return try value.get()
    }
}

enum DeepThread {
    static func run<T: Sendable, E: Error>(
        name: String,
        stackBytes: Int,
        _ body: @escaping @Sendable () throws(E) -> T,
    ) throws(E) -> T {
        let box = ResultBox<T, E>()
        let thread = Thread {
            SignalRecorder.threadStarted()
            defer { SignalRecorder.threadStopped() }
            let outcome: Result<T, E>
            do {
                try outcome = .success(body())
            } catch let error as E {
                outcome = .failure(error)
            } catch {
                preconditionFailure("The typed worker threw an error outside its declared type.")
            }
            box.fulfill(outcome)
        }
        thread.name = name
        thread.stackSize = stackBytes
        thread.start()
        return try box.wait()
    }
}

final class StdKitCallExecutor: Sendable {
    static let shared = StdKitCallExecutor(
        workerCount: StdKitExecutionPreferences.shared.workerCount,
        workerStackBytes: StdKitExecutionPreferences.shared.workerStackBytes,
    )

    private let queue = JobQueue()
    private let signal = BlockingGate()
    private let workerCount: Int

    private let batchLimit: Int

    private init(workerCount: Int, workerStackBytes: UInt64) {
        self.workerCount = max(1, workerCount)
        batchLimit = Self.batchLimit(for: self.workerCount)
        let stackBytes = Int(clamping: StdKitExecutionPreferences.clampedWorkerStackBytes(workerStackBytes))
        for _ in 0 ..< self.workerCount {
            let thread = Thread { [weak self] in self?.workLoop() }
            thread.name = "dev.rebis.transform.stdk.worker"
            thread.stackSize = stackBytes

            thread.qualityOfService = .utility
            thread.start()
        }
    }

    private func workLoop() {
        SignalRecorder.threadStarted()
        while true {
            guard let job = queue.take(batchLimit: batchLimit) else {
                signal.wait()
                continue
            }

            if Thread.current.qualityOfService != job.quality {
                Thread.current.qualityOfService = job.quality
            }
            job.work()

            if queue.finish(job) {
                signal.signal()
            }
        }
    }

    static func quality(for priority: TaskPriority) -> QualityOfService {
        if priority >= .userInitiated {
            .userInitiated
        } else if priority <= .background {
            .background
        } else {
            .utility
        }
    }

    static func lane(for priority: TaskPriority) -> WorkLane {
        if priority >= .userInitiated { .interface } else { .batch }
    }

    static func batchLimit(for workerCount: Int) -> Int {
        if workerCount >= 3 { workerCount - 1 } else { workerCount }
    }

    func submit<T: Sendable>(_ body: @escaping @Sendable () throws -> T) throws -> T {
        let box = ResultBox<T, any Error>()
        let priority = Task.currentPriority
        queue.push(lane: Self.lane(for: priority), quality: Self.quality(for: priority)) {
            do { try box.fulfill(.success(body())) } catch { box.fulfill(.failure(error)) }
        }
        signal.signal()
        return try box.wait()
    }
}

@unsafe
final class StdKitGroupSubmission {
    let requestArena: UnsafeMutablePointer<StdKitCallArena>
    let surfaceArena: UnsafeMutablePointer<StdKitCallArena>
    let response: StdKitNodeRef?
    let diagnosticChildren: [StdKitNodeRef]

    let envelope: UnsafeMutablePointer<stdk_call_envelope>
    let completion: UnsafeMutablePointer<stdk_completion>
    private var sinkStorage: UnsafeMutableBufferPointer<UInt8>?
    private var sinkConsumed = false
    let workspace: UnsafeMutableRawBufferPointer

    init(
        requestArena: UnsafeMutablePointer<StdKitCallArena>,
        envelope: consuming stdk_call_envelope,
        sink: UnsafeMutableBufferPointer<UInt8>,
        workspace: UnsafeMutableRawBufferPointer,
    ) {
        unsafe self.requestArena = requestArena
        unsafe surfaceArena = .allocate(capacity: 1)
        unsafe surfaceArena.initialize(to: StdKitCallArena())
        let surface = unsafe CallSurface(&surfaceArena.pointee)
        unsafe response = surface.response
        unsafe diagnosticChildren = surface.children
        unsafe self.envelope = .allocate(capacity: 1)
        unsafe self.envelope.initialize(to: envelope)
        unsafe self.envelope.pointee.response = surface.response
        unsafe self.envelope.pointee.diagnostic = surface.root
        unsafe self.envelope.pointee.workspace = workspace.baseAddress?.assumingMemoryBound(to: UInt8.self)
        unsafe self.envelope.pointee.workspace_capacity = UInt64(workspace.count)
        unsafe completion = .allocate(capacity: 1)

        unsafe completion.initialize(
            to: stdk_completion(
                structure_size: UInt32(MemoryLayout<stdk_completion>.size),
                state: 0,
                status: 0,
                reserved: 0,
            ),
        )
        unsafe sinkStorage = sink
        unsafe self.workspace = workspace
    }

    func takeSink() -> UnsafeMutableBufferPointer<UInt8>? {
        let consumed = unsafe sinkConsumed
        guard !consumed, let sink = unsafe sinkStorage else { return nil }

        unsafe sinkConsumed = true
        unsafe sinkStorage = nil
        return unsafe sink
    }

    deinit {
        unsafe workspace.deallocate()
        unsafe envelope.deinitialize(count: 1)
        unsafe envelope.deallocate()
        unsafe completion.deinitialize(count: 1)
        unsafe completion.deallocate()
        unsafe surfaceArena.pointee = StdKitCallArena()
        unsafe surfaceArena.deinitialize(count: 1)
        unsafe surfaceArena.deallocate()
        unsafe requestArena.pointee = StdKitCallArena()
        unsafe requestArena.deinitialize(count: 1)
        unsafe requestArena.deallocate()
        let consumed = unsafe sinkConsumed
        if !consumed {
            unsafe sinkStorage?.deallocate()
        }
    }

    var outcome: StdKitCallOutcome {
        unsafe StdKitCallOutcome(status: completion.pointee.status, response: response, children: diagnosticChildren)
    }
}

extension QualityOfService {
    var qosClass: DispatchQoS.QoSClass {
        switch self {
        case .default:
            .default

        case .userInteractive:
            .userInteractive

        case .userInitiated:
            .userInitiated

        case .utility:
            .utility

        case .background:
            .background

        @unknown default:
            .default
        }
    }
}

final class StdKitGroupExecutor: Sendable {
    let permits: BlockingGate
    let completed = BlockingGate()
    private let quality: DispatchQoS.QoSClass
    private let inFlight = Locked<Int>(0)
    private let peak = Locked<Int>(0)

    init(concurrency: Int, quality: QualityOfService) {
        self.quality = quality.qosClass
        permits = BlockingGate(count: max(1, concurrency))
    }

    var peakInFlight: Int {
        peak.withLock { $0 }
    }

    func submit(_ task: stdk_task) {
        DispatchQueue.global(qos: quality).async {
            self.permits.wait()
            defer { self.permits.signal() }
            let current = self.inFlight.withLock { value -> Int in
                value += 1
                return value
            }
            self.peak.withLock { $0 = max($0, current) }
            _ = unsafe task.invoke(unsafe task.context)
            self.inFlight.withLock { $0 -= 1 }
            self.completed.signal()
        }
    }
}

enum StdKitSubmission {
    private static let pollInterval: TimeInterval = 0.05

    static func runGroup(
        _ submissions: [StdKitGroupSubmission],
        concurrency: Int,
        shouldContinue: @Sendable () -> Bool,
        context: String,
    ) throws {
        if unsafe submissions.isEmpty { return }

        try StdKitABIValidator.ensure()

        let executor = StdKitGroupExecutor(
            concurrency: concurrency,
            quality: StdKitCallExecutor.quality(for: Task.currentPriority),
        )
        var records: [stdk_submission] = unsafe submissions.map { box in
            unsafe stdk_submission(
                call: box.envelope,
                completion: box.completion,
            )
        }

        let vtable = UnsafeMutablePointer<stdk_executor_vtable>.allocate(capacity: 1)
        unsafe vtable.initialize(to: stdk_executor_vtable(run: groupExecutorRun))
        defer {
            unsafe vtable.deinitialize(count: 1)
            unsafe vtable.deallocate()
        }
        let executorRef = unsafe Unmanaged.passUnretained(executor)
        var cExecutor = unsafe stdk_executor(ptr: unsafe executorRef.toOpaque(), vtable: vtable)

        let status = unsafe stdk_group(&records, UInt64(records.count), &cExecutor)
        guard status == 0 else {
            throw StdKitError.from(status: status, context: context)
        }

        try unsafe awaitAll(submissions, executor: executor, shouldContinue: shouldContinue)
    }

    private static func awaitAll(
        _ submissions: [StdKitGroupSubmission],
        executor: StdKitGroupExecutor,
        shouldContinue: @Sendable () -> Bool,
    ) throws {
        var unfinished = unsafe Set(submissions.indices)
        var cancelled = false
        while !unfinished.isEmpty {
            if !cancelled, !shouldContinue() {
                cancelled = true
                for index in unfinished {
                    unsafe stdk_cancel(submissions[index].completion)
                }
            }
            var harvested = false

            var finished: [Int] = []
            for index in unfinished {
                _ = unsafe stdk_poll(submissions[index].completion)
                if unsafe submissions[index].completion.pointee.state == 1 {
                    finished.append(index)
                    harvested = true
                }
            }
            for index in finished {
                unfinished.remove(index)
            }
            if !unfinished.isEmpty, !harvested {
                _ = executor.completed.wait(until: Date().addingTimeInterval(pollInterval))
            }
        }
        if cancelled {
            throw CancellationError()
        }
    }
}

private func groupExecutorRun(_ ptr: UnsafeMutableRawPointer?, _ task: stdk_task) -> UInt32 {
    guard let raw = unsafe ptr else { return 8 }

    let executor = unsafe Unmanaged<StdKitGroupExecutor>.fromOpaque(raw).takeUnretainedValue()
    unsafe executor.submit(task)
    return 0
}
