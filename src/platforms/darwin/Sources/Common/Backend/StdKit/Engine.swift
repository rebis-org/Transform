internal import kernel
import Foundation
@unsafe @preconcurrency import Library
import os
import Substrate

enum Retry {
    static func capacity(current: Int, required: UInt64, ceiling: UInt64) throws(StdKitError) -> Int {
        guard current >= 0, UInt64(current) <= ceiling, required <= ceiling else {
            throw StdKitError.resourceLimit(
                "workspace requirement \(required) exceeds the allocation ceiling.",
            )
        }

        let limit = Int(clamping: ceiling)
        let doubled = current.multipliedReportingOverflow(by: 2)
        let doubledClamped = doubled.overflow ? limit : min(doubled.partialValue, limit)
        let grown = max(Int(clamping: required), doubledClamped)
        guard grown > current else {
            throw StdKitError.resourceLimit(
                "workspace cannot grow past the allocation ceiling.",
            )
        }

        return grown
    }

    struct Budget: ~Copyable {
        private(set) var current: Int
        let ceiling: UInt64
        private let totalRounds: Int
        private(set) var roundsLeft: Int

        init(initial: Int, ceiling: UInt64, rounds: Int) {
            current = initial
            self.ceiling = ceiling
            totalRounds = max(rounds, 0)
            roundsLeft = totalRounds
        }

        var admitsAnotherRound: Bool {
            roundsLeft > 0
        }

        var usedRounds: Int {
            totalRounds - roundsLeft
        }

        mutating func advance(required: UInt64) throws(StdKitError) {
            roundsLeft -= 1
            current = try Retry.capacity(current: current, required: required, ceiling: ceiling)
        }
    }

    static func drive<T>(
        _ budget: inout Budget,
        isRetryable: (StdKitError) -> Bool,
        exhausted: (StdKitError, Int) -> StdKitError = { error, _ in error },
        onAdvance: (Int, Int) -> Void = { _, _ in },
        attempt: (Int) throws -> T,
    ) throws -> T {
        while true {
            do {
                return try attempt(budget.current)
            } catch let error as StdKitError where isRetryable(error) {
                guard budget.admitsAnotherRound else { throw exhausted(error, budget.current) }

                try budget.advance(required: error.required)
                onAdvance(budget.current, budget.usedRounds)
            }
        }
    }
}

func kernelCheck(
    _ status: kernel_status,
    peak: Int = 0,
    context: String = "the kernel call",
) throws(StdKitError) {
    guard status == KERNEL_STATUS_OK else {
        throw KernelClient.kernelError(status, peak: peak, context: context)
    }
}

enum StdKitSource: Sendable {
    case empty
    case bytes(Data)
}

enum StdKitParameterSpec: Sendable {
    case scalar(family: UInt16, ordinal: UInt32, value: UInt64, commands: UInt32)
    case bytes(BytesParameters)
    case entry(children: [EntryChild])

    case volume(Data)

    struct BytesParameters: Sendable {
        var family: UInt16
        var ordinal: UInt32
        var data: Data
        var commands: UInt32
        var direction: StdKitDirection
    }

    enum EntryChild: Sendable {
        case scalar(ordinal: UInt32, value: UInt64, commands: UInt32)
        case bytes(ordinal: UInt32, data: Data, commands: UInt32, direction: StdKitDirection)
    }

    mutating func zeroizeSecrets() {
        var secret = takeSecretData()
        secret?.zeroize()
    }

    private mutating func takeSecretData() -> Data? {
        guard case let .bytes(parameters) = self,
              parameters.family == StdKitParameterFamily.crypto
        else {
            return nil
        }

        self = .bytes(.init(
            family: parameters.family,
            ordinal: parameters.ordinal,
            data: Data(),
            commands: parameters.commands,
            direction: parameters.direction,
        ))
        return parameters.data
    }
}

struct StdKitCallPlan: Sendable {
    var operation: StdKitID
    var profile: StdKitID
    var targetCommand: StdKitID?
    var source: StdKitSource
    var capabilities: UInt64 = StdKitResourceCapability.directBuffer
    var params: [StdKitParameterSpec] = []

    var usesCryptoProfile: Bool = false

    var usesPlanningBound: Bool = true
    var resourceLimit: UInt64 = 0

    mutating func zeroizeSecrets() {
        for index in params.indices {
            params[index].zeroizeSecrets()
        }
    }

    mutating func appendEncryption(_ options: StdKitEncryptionOptions?) throws {
        let crypto = try StdKitParameterSpec.encryptionParams(options)
        guard !crypto.isEmpty else { return }

        usesCryptoProfile = true
        params.append(contentsOf: crypto)
    }
}

extension StdKitParameterSpec {
    static let queryWrite = StdKitCommandMask.query | StdKitCommandMask.write

    static func scalarParam(
        family: UInt16,
        ordinal: UInt32,
        value: UInt64,
        commands: UInt32 = StdKitParameterSpec.queryWrite,
    ) -> StdKitParameterSpec {
        .scalar(family: family, ordinal: ordinal, value: value, commands: commands)
    }

    static func scalarParams(
        family: UInt16,
        _ pairs: [(UInt32, UInt64)],
        commands: UInt32 = StdKitParameterSpec.queryWrite,
        excluding: UInt64? = 0,
    ) -> [StdKitParameterSpec] {
        pairs.filter { _, value in excluding.map { value != $0 } ?? true }
            .map { scalarParam(family: family, ordinal: $0.0, value: $0.1, commands: commands) }
    }

    static func dictionaryParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.lzma,
            ordinal: StdKitLzmaParameter.dictionary,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func windowParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.zstd,
            ordinal: StdKitZstdParameter.window,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func seekableFrameSizeParam(_ size: UInt64) -> StdKitParameterSpec? {
        guard size > 0 else { return nil }

        return .scalar(
            family: StdKitParameterFamily.seekable,
            ordinal: StdKitSeekableParameter.frameSize,
            value: size,
            commands: queryWrite,
        )
    }

    static func archiveVolumeSizeParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.archive,
            ordinal: StdKitArchiveParameter.archiveVolumeSize,
            value: size,
            commands: queryWrite,
        )
    }

    static func encryptionParams(_ options: StdKitEncryptionOptions?) throws -> [StdKitParameterSpec] {
        guard let options, !options.password.isEmpty else { return [] }
        guard options.password.count <= StdKitEncryptionOptions.maxPasswordLength else {
            throw StdKitError.invalidCall(
                "The password exceeds \(StdKitEncryptionOptions.maxPasswordLength) characters.",
            )
        }

        var params: [StdKitParameterSpec] = [
            .bytes(.init(family: StdKitParameterFamily.crypto, ordinal: StdKitCryptoParameter.password, data: Data(options.password.utf8), commands: StdKitCommandMask.all, direction: .in)),
        ]

        params.append(scalarParam(
            family: StdKitParameterFamily.crypto,
            ordinal: StdKitCryptoParameter.algorithm,
            value: options.algorithm,
            commands: StdKitCommandMask.all,
        ))

        params.append(contentsOf: scalarParams(
            family: StdKitParameterFamily.crypto,
            [
                (StdKitCryptoParameter.kdfRoundsLimit, options.kdfRoundsLimit),
                (StdKitCryptoParameter.passwordLifetime, options.passwordLifetime),
            ],
            commands: StdKitCommandMask.all,
        ))
        return params
    }
}

extension StdKitCallPlan {
    static func write(
        _ profile: StdKitID,
        payload: Data,
        params: [StdKitParameterSpec] = [],
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
    ) -> StdKitCallPlan {
        StdKitCallPlan(
            operation: .write,
            profile: profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: params,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
        )
    }

    static func read(
        _ profile: StdKitID,
        payload: Data,
        params: [StdKitParameterSpec] = [],
        resourceLimit: UInt64 = 0,

        usesPlanningBound: Bool = true,
    ) -> StdKitCallPlan {
        StdKitCallPlan(
            operation: .read,
            profile: profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: params,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
        )
    }
}

extension StdKitParameterSpec {
    static func gzipMetadataParams(_ options: StdKitGzipMetadataOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.gzip, [
            (StdKitGzipParameter.modificationTime, options.modificationTime),
            (StdKitGzipParameter.extraFlags, options.extraFlags),
            (StdKitGzipParameter.text, options.text),
            (StdKitGzipParameter.headerCRC, options.headerCRC),
        ])
        if options.operatingSystem != 255 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.gzip,
                ordinal: StdKitGzipParameter.operatingSystem,
                value: options.operatingSystem,
            ))
        }
        if !options.extra.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.extra, data: options.extra, commands: Self.queryWrite, direction: .in)))
        }
        if !options.name.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.name, data: Data(options.name.utf8), commands: Self.queryWrite, direction: .in)))
        }
        if !options.comment.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.comment, data: Data(options.comment.utf8), commands: Self.queryWrite, direction: .in)))
        }
        return params
    }

    static func zstdParams(_ options: StdKitZstdCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.zstd, [
            (StdKitZstdParameter.hashBits, options.hashBits),
            (StdKitZstdParameter.maxChain, options.maxChain),
            (StdKitZstdParameter.niceLen, options.niceLen),
            (StdKitZstdParameter.searchWindow, options.searchWindow),
            (StdKitZstdParameter.lazy, options.lazy),
            (StdKitZstdParameter.skipInteriorInsert, options.skipInteriorInsert),
            (StdKitZstdParameter.doubleHash, options.doubleHash),
            (StdKitZstdParameter.rowMatch, options.rowMatch),
        ])
        if let strategy = options.strategy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitZstdParameter.strategy,
                value: strategy.rawValue,
            ))
        }
        if let entropy = options.entropy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitZstdParameter.entropy,
                value: entropy ? 1 : 0,
            ))
        }

        if !options.dictionary.isEmpty {
            params.insert(
                .bytes(.init(
                    family: StdKitParameterFamily.zstd,
                    ordinal: StdKitZstdParameter.dictionary,
                    data: options.dictionary,
                    commands: Self.queryWrite,
                    direction: .in,
                )),
                at: 0,
            )
        }
        return params
    }

    static func lzmaCompressionParams(_ options: StdKitLzmaCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(family: StdKitParameterFamily.lzma, [
            (StdKitLzmaParameter.matchFinderDepth, options.matchFinderDepth),
            (StdKitLzmaParameter.lazy, options.lazy),
            (StdKitLzmaParameter.niceLen, options.niceLen),
            (StdKitLzmaParameter.matchFinder, options.matchFinder),
        ])
    }

    static func deflateParams(_ options: StdKitFlateCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.deflate, [
            (StdKitDeflateParameter.good, options.good),
            (StdKitDeflateParameter.nice, options.nice),
            (StdKitDeflateParameter.lazy, options.lazy),
            (StdKitDeflateParameter.chain, options.chain),
        ])

        if options.optimal != 0 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.deflate,
                ordinal: StdKitDeflateParameter.optimal,
                value: options.optimal,
            ))
        } else if let strategy = options.strategy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.deflate,
                ordinal: StdKitDeflateParameter.strategy,
                value: strategy.rawValue,
            ))
        }
        return params
    }

    static func xzParams(_ options: StdKitXZCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.xz, [
            (StdKitXzParameter.check, options.check),
            (StdKitXzParameter.filters, options.filters),
        ])
        if let blockSize = options.blockSize {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.xz,
                ordinal: StdKitXzParameter.blockSize,
                value: blockSize,
            ))
        }

        if options.filters == StdKitXZFilter.delta.rawValue, let distance = options.deltaDistance {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.delta,
                ordinal: StdKitDeltaParameter.distance,
                value: distance,
            ))
        }
        return params
    }

    static func brotliParams(_ options: StdKitBrotliCompressionOptions) -> [StdKitParameterSpec] {
        [
            scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitBrotliParameter.quality,
                value: options.quality,
            ),
        ]
    }

    static func ppmdParams(_ options: StdKitPpmdCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(family: StdKitParameterFamily.ppmd, [
            (StdKitPpmdParameter.order, options.order),
            (StdKitPpmdParameter.memory, options.memory),
        ], excluding: nil)
    }

    static func ppmdUnpackSizeParam(_ size: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.ppmd,
            ordinal: StdKitPpmdParameter.unpackSize,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func bcjParams(_ options: StdKitBcjCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(
            family: StdKitParameterFamily.delta,
            [
                (StdKitBcjParameter.kind, options.kind),
                (StdKitBcjParameter.startOffset, options.startOffset),
            ],
            commands: StdKitCommandMask.all,
            excluding: nil,
        )
    }

    static func deltaDistanceParam(_ distance: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.delta,
            ordinal: StdKitDeltaParameter.distance,
            value: distance,
            commands: StdKitCommandMask.all,
        )
    }

    static func bcj2DecodeParams(_ options: StdKitBcj2DecodingOptions) -> [StdKitParameterSpec] {
        var params: [StdKitParameterSpec] = []
        for (ordinal, stream) in [
            (StdKitBcj2Parameter.callStream, options.callStream),
            (StdKitBcj2Parameter.jumpStream, options.jumpStream),
            (StdKitBcj2Parameter.rcStream, options.rcStream),
        ] where !stream.isEmpty {
            params.append(.bytes(.init(
                family: StdKitParameterFamily.delta,
                ordinal: ordinal,
                data: stream,
                commands: StdKitCommandMask.all,
                direction: .in,
            )))
        }
        if options.unpackedSize > 0 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.delta,
                ordinal: StdKitBcj2Parameter.unpackedSize,
                value: options.unpackedSize,
                commands: StdKitCommandMask.all,
            ))
        }
        return params
    }

    static func rarRecoveryParam(_ percent: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.rar,
            ordinal: StdKitRarParameter.recoveryPercent,
            value: percent,
        )
    }

    static func sevenZipHeaderParam(_ encode: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.sevenZip,
            ordinal: StdKitSevenZipParameter.headerEncode,
            value: encode,
            commands: StdKitCommandMask.all,
        )
    }

    static func rarHeaderParam(_ options: StdKitRARCompressionOptions) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.rar,
            ordinal: StdKitRarParameter.headerEncode,
            value: options.encryptHeaders ? 2 : 0,
            commands: StdKitCommandMask.all,
        )
    }
}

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
                    _ = unsafe stdk_cancel(submissions[index].completion)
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
