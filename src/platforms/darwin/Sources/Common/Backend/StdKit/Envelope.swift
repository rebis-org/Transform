import Foundation
@unsafe @preconcurrency import StdK
import Substrate

enum Retry {
    static func capacity(current: Int, required: UInt64, ceiling: UInt64) throws -> Int {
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

        mutating func advance(required: UInt64) throws {
            roundsLeft -= 1
            current = try Retry.capacity(current: current, required: required, ceiling: ceiling)
        }
    }

    static func drive<T>(
        _ budget: inout Budget,
        isRetryable: (StdKitError) -> Bool,
        onAdvance: (Int, Int) -> Void = { _, _ in },
        attempt: (Int) throws -> T,
    ) throws -> T {
        while true {
            do {
                return try attempt(budget.current)
            } catch let error as StdKitError where isRetryable(error) && budget.admitsAnotherRound {
                try budget.advance(required: error.required)
                onAdvance(budget.current, budget.usedRounds)
            }
        }
    }
}

enum Envelope {
    private static let minimumWorkspaceBytes = 1 << 16
    private static let entryReadFloor = 4_096
    private static let catalogInitialBytes = 256 * 1_024
    private static let catalogCeiling: UInt64 = 16 * 1_024 * 1_024
    private static let catalogGrowthRounds = 4

    @unsafe
    static func partsFromSink(
        _ sink: UnsafeMutableBufferPointer<UInt8>,
        tails: [StdKitNodeRef],
        size: Int,
        context: String,
    ) throws -> [Data] {
        var lengths: [Int] = []
        if unsafe !tails.isEmpty {
            for index in 0 ..< (unsafe tails.count) {
                lengths.append(Int(clamping: unsafe tails[index].pointee.byte_length))
            }
        }
        while let last = lengths.last, last == 0 {
            lengths.removeLast()
        }

        var tailBytes = 0
        for length in lengths {
            let (sum, overflow) = tailBytes.addingReportingOverflow(length)
            guard !overflow, sum <= size else {
                throw StdKitError.invalidOutput("\(context): StdK answered tails exceeding the \(size)-byte set.")
            }

            tailBytes = sum
        }
        guard let base = sink.baseAddress else {
            throw StdKitError.invalidOutput("\(context): StdK sink has no storage.")
        }

        var offset = size - tailBytes
        var parts = [unsafe Data(bytes: base, count: offset)]
        for length in lengths {
            parts.append(unsafe Data(bytes: base + offset, count: length))
            offset += length
        }
        return parts
    }

    static func run(
        operation: StdKitID,
        requestHead: StdKitNodeRef?,
        workspace: UnsafeMutableRawBufferPointer?,
    ) throws -> StdKitCallOutcome {
        var surfaceArena = unsafe StdKitCallArena()
        let surface = unsafe CallSurface(&surfaceArena)

        var envelope = unsafe stdk_call_envelope()
        unsafe envelope.structure_size = UInt32(MemoryLayout<stdk_call_envelope>.size)
        unsafe envelope.operation.low = operation.low
        unsafe envelope.operation.high = operation.high
        unsafe envelope.request = unsafe requestHead
        unsafe envelope.response = unsafe surface.response
        unsafe envelope.diagnostic = unsafe surface.root
        unsafe envelope.workspace = workspace?.baseAddress?.assumingMemoryBound(to: UInt8.self)
        unsafe envelope.workspace_capacity = UInt64(workspace?.count ?? 0)

        return try unsafe run(
            envelope: &envelope,
            response: surface.response,
            diagnosticChildren: surface.children,
            workspace: workspace,
        )
    }

    static func run(
        envelope: inout stdk_call_envelope,
        response: StdKitNodeRef?,
        diagnosticChildren: [StdKitNodeRef],
        workspace: UnsafeMutableRawBufferPointer?,
    ) throws -> StdKitCallOutcome {
        try StdKitABIValidator.ensure()
        unsafe envelope.workspace = workspace?.baseAddress?.assumingMemoryBound(to: UInt8.self)
        unsafe envelope.workspace_capacity = UInt64(workspace?.count ?? 0)

        let status = Logs.withSpan("engine.envelope", category: .engine) { _ in
            unsafe stdk_call(&envelope)
        }
        return unsafe StdKitCallOutcome(status: status, response: response, children: diagnosticChildren)
    }

    @unsafe
    static func runWithWorkspaceRetry(
        operation: StdKitID,
        requestHead: StdKitNodeRef?,
        context: String,
        growth: Growth,
    ) throws -> StdKitCallOutcome {
        let chain = unsafe NodeChainBox(requestHead)
        return try StdKitCallExecutor.shared.submit {
            do {
                return try unsafe runWorkspace(context: context, growth: growth) { workspace, _ in
                    let outcome = try unsafe run(
                        operation: operation, requestHead: chain.head, workspace: workspace,
                    )
                    return try check(outcome, context: context, reporting: false)
                }
            } catch {
                report(error, context: context)
                throw error
            }
        }
    }

    static func check(
        _ outcome: StdKitCallOutcome,
        context: String,
        reporting: Bool = true,
    ) throws -> StdKitCallOutcome {
        guard !outcome.ok else { return outcome }

        let error = StdKitError.from(
            status: outcome.status,
            context: context,
            required: outcome.requiredCapacity,
            available: outcome.availableCapacity,
            downstreamStatus: outcome.downstreamStatus,
            cryptoCause: outcome.cryptoCause,

            workspace: outcome.workspaceRequiredCapacity.map {
                (required: $0, available: outcome.workspaceAvailableCapacity ?? 0)
            },
            subject: outcome.subject,
        )
        if reporting {
            report(error, context: context)
        }
        throw error
    }

    private static func report(_ error: any Error, context: String) {
        Logs.emit(
            "engine.callFailed",
            category: .engine,
            level: .error,
            message: failure("call StdK", context),
            fields: ["context": .text(context)],
            error: error,
        )
    }

    struct Growth: Sendable {
        var initialBytes: Int
        var maxGrowthRounds: Int
        var maxBytes: UInt64
    }

    @unsafe
    static func runWorkspace(
        context: String,
        growth: Growth,
        _ attempt: (UnsafeMutableRawBufferPointer, UInt64) throws -> StdKitCallOutcome,
    ) throws -> StdKitCallOutcome {
        var budget = Retry.Budget(
            initial: max(growth.initialBytes, minimumWorkspaceBytes),
            ceiling: growth.maxBytes,
            rounds: growth.maxGrowthRounds,
        )
        return try Retry.drive(
            &budget,
            isRetryable: { $0.code == .insufficientWorkspace },
            onAdvance: { capacity, round in
                Logs.emit(
                    "engine.workspace.grown",
                    category: .engine,
                    level: .info,
                    fields: [
                        "capacity": .integer(Int64(capacity)),
                        "round": .integer(Int64(round)),
                    ],
                )
            },
        ) { capacity in
            guard UInt64(capacity) <= growth.maxBytes else {
                throw StdKitError.resourceLimit(
                    "\(context): workspace size \(capacity) exceeds the allocation ceiling.",
                )
            }

            let workspace = UnsafeMutableRawBufferPointer.allocate(
                byteCount: capacity, alignment: 64,
            )
            defer { unsafe workspace.deallocate() }
            return try unsafe attempt(workspace, UInt64(capacity))
        }
    }

    static func grownCapacity(current: Int, required: UInt64, ceiling: UInt64) throws -> Int {
        try Retry.capacity(current: current, required: required, ceiling: ceiling)
    }

    @unsafe
    static func prepare(
        plan: StdKitCallPlan,
        sinkBuffer: UnsafeMutableBufferPointer<UInt8>,
        includeSink: Bool,
        execution: StdKitExecutionPreferences,
        arena: UnsafeMutablePointer<StdKitCallArena>,
    ) throws -> stdk_call_envelope {
        var refs = unsafe [StdKitNodeRef]()
        unsafe refs.append(arena.pointee.profileNode(plan.profile))
        if let target = plan.targetCommand {
            unsafe refs.append(arena.pointee.targetCommandNode(target))
        }
        switch plan.source {
        case .empty:
            unsafe refs.append(arena.pointee.emptySource())

        case let .bytes(data):
            unsafe refs.append(arena.pointee.sourceSpan(data))
        }
        if includeSink {
            unsafe refs.append(arena.pointee.sinkSpan(sinkBuffer))
        }
        let capabilities = execution.resourceCapabilities != 0
            ? execution.resourceCapabilities
            : plan.capabilities
        unsafe refs.append(
            arena.pointee.scalarParam(
                family: StdKitParameterFamily.protocol,
                ordinal: StdKitProtocolParameter.resourceCapabilities,
                value: capabilities,
                commandMask: StdKitCommandMask.all,
            ),
        )
        if execution.provider != 0 {
            unsafe refs.append(
                arena.pointee.scalarParam(
                    family: StdKitParameterFamily.protocol,
                    ordinal: StdKitProtocolParameter.provider,
                    value: execution.provider,
                    commandMask: StdKitCommandMask.all,
                ),
            )
        }
        if plan.usesCryptoProfile {
            unsafe refs.append(arena.pointee.cryptoProfileNode())
        }
        try unsafe appendDeliveryParam(plan: plan, execution: execution, arena: &arena.pointee, refs: &refs)
        for spec in plan.params {
            unsafe refs.append(materialize(spec, in: &arena.pointee))
        }
        if plan.resourceLimit != 0 {
            unsafe refs.append(
                arena.pointee.scalarParam(
                    family: StdKitParameterFamily.protocol,
                    ordinal: StdKitProtocolParameter.resourceLimit,
                    value: plan.resourceLimit,
                    commandMask: StdKitCommandMask.all,
                ),
            )
        }
        let effectiveCommand = if plan.operation == .query {
            plan.targetCommand
        } else {
            plan.operation
        }
        if plan.usesPlanningBound, effectiveCommand == .write,
           let bound = Self.planningBound(
               for: Self.inputSize(of: plan.source), profile: plan.profile,
           ) {
            unsafe refs.append(arena.pointee.planningBoundNode(bound))
        }
        guard let head = unsafe StdKitCallArena.link(refs) else {
            throw StdKitError.invalidOutput("The request chain is empty.")
        }

        var envelope = unsafe stdk_call_envelope()
        unsafe envelope.structure_size = UInt32(MemoryLayout<stdk_call_envelope>.size)
        unsafe envelope.operation.low = plan.operation.low
        unsafe envelope.operation.high = plan.operation.high
        unsafe envelope.request = unsafe head
        return unsafe envelope
    }

    @unsafe
    static func execute(
        plan: StdKitCallPlan,
        sinkBuffer: UnsafeMutableBufferPointer<UInt8>,
        includeSink: Bool,
        execution: StdKitExecutionPreferences,
        context: String,
    ) throws -> StdKitCallOutcome {
        var arena = unsafe StdKitCallArena()
        let envelope = try withUnsafeMutablePointer(to: &arena) { arenaPointer in
            try unsafe prepare(
                plan: plan,
                sinkBuffer: sinkBuffer,
                includeSink: includeSink,
                execution: execution,
                arena: arenaPointer,
            )
        }
        return try unsafe finishExecute(
            plan: plan, head: unsafe envelope.request, context: context, execution: execution,
        )
    }

    @unsafe
    static func runDigest(
        plan: StdKitCallPlan,
        digestByteCount: Int,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let capacity = max(digestByteCount, 64)
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
        defer { unsafe buffer.deallocate() }

        let outcome = try unsafe execute(
            plan: plan,
            sinkBuffer: buffer,
            includeSink: true,
            execution: execution,
            context: context,
        )
        _ = try check(outcome, context: context)
        guard outcome.responseByteLength == UInt64(digestByteCount) else {
            throw StdKitError.invalidOutput(
                "\(context): the engine returned \(outcome.responseByteLength) bytes for a \(digestByteCount)-byte digest.",
            )
        }
        guard let base = buffer.baseAddress else {
            throw StdKitError.invalidOutput("\(context): the engine reported no digest buffer.")
        }

        return unsafe Data(bytes: base, count: digestByteCount)
    }

    private static func appendDeliveryParam(
        plan: StdKitCallPlan,
        execution: StdKitExecutionPreferences,
        arena: inout StdKitCallArena,
        refs: inout [StdKitNodeRef],
    ) throws {
        let delivery = Self.deliveryMode(for: plan.profile, execution: execution)
        if delivery != 0, !plan.profile.supportsVerifiedDelivery {
            throw StdKitError.unsupportedOperation(
                "Verified delivery is not supported by the \(plan.profile.profileDisplayName) profile. Set Delivery mode to Auto in Settings > Engine.",
            )
        }
        if delivery != 0 {
            unsafe refs.append(
                arena.scalarParam(
                    family: StdKitParameterFamily.protocol,
                    ordinal: StdKitProtocolParameter.deliveryMode,
                    value: delivery,
                    commandMask: StdKitCommandMask.all,
                ),
            )
        }
    }

    private static func finishExecute(
        plan: StdKitCallPlan,
        head: StdKitNodeRef,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> StdKitCallOutcome {
        try unsafe runWithWorkspaceRetry(
            operation: plan.operation,
            requestHead: head,
            context: context,
            growth: .init(
                initialBytes: Int(clamping: execution.workspaceInitialBytes),
                maxGrowthRounds: execution.workspaceMaxGrowthRounds,
                maxBytes: execution.effectiveMaxOutputAllocation,
            ),
        )
    }

    @unsafe
    private static func materialize(
        _ spec: StdKitParameterSpec, in arena: inout StdKitCallArena,
    ) -> StdKitNodeRef {
        switch spec {
        case let .scalar(family, ordinal, value, commands):
            unsafe arena.scalarParam(
                family: family, ordinal: ordinal, value: value, commandMask: commands,
            )

        case let .bytes(parameters):
            unsafe arena.bytesParam(
                family: parameters.family,
                ordinal: parameters.ordinal,
                data: parameters.data,
                commandMask: parameters.commands,
                direction: parameters.direction,
            )

        case let .volume(data):
            unsafe arena.volumeParam(data: data)

        case let .entry(children):
            unsafe arena.entryParam(children: children.map {
                switch $0 {
                case let .scalar(ordinal, value, commands):
                    unsafe arena.entryChildScalar(ordinal: ordinal, value: value, commandMask: commands)

                case let .bytes(ordinal, data, commands, direction):
                    unsafe arena.entryChildBytes(
                        ordinal: ordinal, data: data, commandMask: commands, direction: direction,
                    )
                }
            })
        }
    }

    static func runOutput(
        plan: StdKitCallPlan,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let initialCapacity: Int
        if plan.usesPlanningBound {
            let size = try plannedSize(plan: plan, context: context, execution: execution)
            guard size > 0 else { return Data() }

            initialCapacity = size
        } else {
            let inputSize = Self.inputSize(of: plan.source)

            initialCapacity = Int(clamping: inputSize.addingClamped(inputSize / 4).addingClamped(65_536))
        }
        return try runSink(
            plan: plan,
            initialCapacity: initialCapacity,
            context: context,
            execution: execution,
        )
    }

    @unsafe
    static func runResponse(
        plan: StdKitCallPlan,
        sinkBuffer: UnsafeMutableBufferPointer<UInt8>,
        includeSink: Bool,
        context: String,
        execution: StdKitExecutionPreferences,
        children: (UnsafeMutablePointer<StdKitCallArena>) throws -> [StdKitNodeRef],
        read: ([StdKitNodeRef], StdKitCallOutcome) throws -> Void,
    ) throws -> StdKitCallOutcome {
        try unsafe runWorkspace(
            context: context,
            growth: .init(
                initialBytes: Int(clamping: execution.workspaceInitialBytes),
                maxGrowthRounds: execution.workspaceMaxGrowthRounds,
                maxBytes: execution.effectiveMaxOutputAllocation,
            ),
        ) { workspace, capacity in
            var arena = unsafe StdKitCallArena()
            return try withUnsafeMutablePointer(to: &arena) { arenaPointer in
                let prepared = try unsafe prepare(
                    plan: plan,
                    sinkBuffer: sinkBuffer,
                    includeSink: includeSink,
                    execution: execution,
                    arena: arenaPointer,
                )
                let tailNodes = try unsafe children(arenaPointer)
                let surface = unsafe CallSurface(&arenaPointer.pointee, responseChildren: tailNodes)
                var envelope = unsafe prepared
                unsafe envelope.response = surface.response
                unsafe envelope.diagnostic = surface.root
                unsafe envelope.workspace = workspace.baseAddress?.assumingMemoryBound(to: UInt8.self)
                unsafe envelope.workspace_capacity = capacity
                let outcome = try unsafe run(
                    envelope: &envelope,
                    response: surface.response,
                    diagnosticChildren: surface.children,
                    workspace: workspace,
                )
                _ = try check(outcome, context: context)
                try unsafe read(tailNodes, outcome)
                return outcome
            }
        }
    }

    @unsafe
    private static func volumeTailNodes(
        _ arena: UnsafeMutablePointer<StdKitCallArena>,
        count: Int,
        capacity: Int,
    ) -> [StdKitNodeRef] {
        var nodes = unsafe [StdKitNodeRef]()
        for _ in 0 ..< count {
            unsafe nodes.append(arena.pointee.responseVolumePart(capacity: capacity))
        }
        return unsafe nodes
    }

    static func runPartsOutput(
        plan: StdKitCallPlan,
        volumeSize: UInt64,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        let size = try plannedSize(plan: plan, context: context, execution: execution)
        guard size > 0 else { return [] }
        guard UInt64(size) <= execution.effectiveMaxOutputAllocation else {
            throw StdKitError.resourceLimit("\(context): output size \(size) exceeds the allocation ceiling.")
        }
        guard volumeSize > 0, volumeSize <= UInt64(Int.max) else {
            throw StdKitError.invalidCall("\(context): the volume granularity must be positive.")
        }

        let sink = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: size)
        defer { unsafe sink.deallocate() }
        let box = unsafe SinkBox(sink)

        return try StdKitCallExecutor.shared.submit {
            try unsafe runPartsOnWorker(
                plan: plan,
                sink: box.buffer,
                size: size,
                volumeSize: volumeSize,
                context: context,
                execution: execution,
            )
        }
    }

    private static func runPartsOnWorker(
        plan: StdKitCallPlan,
        sink: UnsafeMutableBufferPointer<UInt8>,
        size: Int,
        volumeSize: UInt64,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        var budget = Retry.Budget(
            initial: max(size / Int(volumeSize), 1),
            ceiling: UInt64.max,
            rounds: 4,
        )
        return try Retry.drive(
            &budget,
            isRetryable: { $0.code == .insufficientCapacity },
        ) { tails in
            var parts: [Data]?
            _ = try unsafe runResponse(
                plan: plan,
                sinkBuffer: sink,
                includeSink: true,
                context: context,
                execution: execution,
                children: { arena in
                    unsafe Self.volumeTailNodes(arena, count: tails, capacity: Int(volumeSize))
                },
                read: { nodes, _ in
                    parts = try unsafe partsFromSink(sink, tails: nodes, size: size, context: context)
                },
            )
            guard let parts else {
                throw StdKitError.internalFailure("\(context): the split write settled without parts.")
            }

            return parts
        }
    }

    private static func runSink(
        plan: StdKitCallPlan,
        initialCapacity: Int,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try unsafe withGrowingSink(
            initialCapacity: initialCapacity,
            context: context,
            execution: execution,
        ) { buffer in
            try unsafe execute(
                plan: plan,
                sinkBuffer: buffer,
                includeSink: true,
                execution: execution,
                context: context,
            )
        }
    }

    struct EntryReadTarget: Sendable {
        var profile: StdKitID
        var source: Data
        var ordinal: UInt64
        var expectedSize: UInt64?

        var volumes: [Data] = []
    }

    static func readEntry(
        _ target: EntryReadTarget,
        context: String,
        encryption: StdKitEncryptionOptions? = nil,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        if target.expectedSize == 0 { return Data() }

        var plan = try entryReadPlan(target, resourceLimit: resourceLimit, encryption: encryption)
        defer { plan.zeroizeSecrets() }

        return try runSink(
            plan: plan,
            initialCapacity: max(entryReadFloor, target.expectedSize.map { Int(clamping: $0) } ?? 0),
            context: context,
            execution: execution,
        )
    }

    @unsafe
    static func readEntriesGroup(
        _ targets: [EntryReadTarget],
        concurrency: Int,
        context: String,
        encryption: StdKitEncryptionOptions? = nil,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
        shouldContinue: @Sendable () -> Bool,
    ) throws -> [Result<Data, any Error>] {
        let submissions: [StdKitGroupSubmission] = try unsafe targets.map { target in
            var plan = try Self.entryReadPlan(target, resourceLimit: resourceLimit, encryption: encryption)
            defer { plan.zeroizeSecrets() }

            let requestArena = UnsafeMutablePointer<StdKitCallArena>.allocate(capacity: 1)
            unsafe requestArena.initialize(to: StdKitCallArena())
            let sink = UnsafeMutableBufferPointer<UInt8>.allocate(
                capacity: max(target.expectedSize.map { Int(clamping: $0) } ?? entryReadFloor, 1),
            )
            let workspace = UnsafeMutableRawBufferPointer.allocate(
                byteCount: max(Int(clamping: execution.workspaceInitialBytes), minimumWorkspaceBytes),
                alignment: 64,
            )
            do {
                let envelope = try unsafe prepare(
                    plan: plan,
                    sinkBuffer: sink,
                    includeSink: true,
                    execution: execution,
                    arena: requestArena,
                )
                return unsafe StdKitGroupSubmission(
                    requestArena: requestArena,
                    envelope: envelope,
                    sink: sink,
                    workspace: workspace,
                )
            } catch {
                unsafe sink.deallocate()
                unsafe workspace.deallocate()
                unsafe requestArena.pointee = StdKitCallArena()
                unsafe requestArena.deinitialize(count: 1)
                unsafe requestArena.deallocate()
                throw error
            }
        }
        try unsafe StdKitSubmission.runGroup(
            submissions,
            concurrency: concurrency,
            shouldContinue: shouldContinue,
            context: context,
        )

        return try unsafe zip(targets, submissions).map { target, box in
            let outcome = unsafe box.outcome
            if !outcome.ok, outcome.status == StdKitStatusCode.insufficientCapacity.rawValue
                || outcome.workspaceRequiredCapacity != nil {
                return try .success(readEntry(
                    target,
                    context: context,
                    encryption: encryption,
                    resourceLimit: resourceLimit,
                    execution: execution,
                ))
            }
            _ = try check(outcome, context: context)

            guard let sink = unsafe box.takeSink() else {
                throw StdKitError.internalFailure("\(context): the read group lost its sink storage.")
            }

            return try .success(unsafe sinkDataTakingOwnership(
                buffer: sink, outcome: outcome, capacity: sink.count, context: context,
            ))
        }
    }

    private static func entryReadPlan(
        _ target: EntryReadTarget,
        resourceLimit: UInt64,
        encryption: StdKitEncryptionOptions?,
    ) throws -> StdKitCallPlan {
        var params: [StdKitParameterSpec] = target.volumes.map { .volume($0) }
        params.append(
            StdKitParameterSpec.scalarParam(
                family: StdKitParameterFamily.archive,
                ordinal: StdKitArchiveParameter.ordinal,
                value: target.ordinal,
                commands: StdKitCommandMask.read,
            ),
        )
        var plan = StdKitCallPlan.read(
            target.profile,
            payload: target.source,
            params: params,
            resourceLimit: resourceLimit,
        )
        try plan.appendEncryption(encryption)
        return plan
    }

    @unsafe
    private static func withGrowingSink(
        initialCapacity: Int,
        context: String,
        execution: StdKitExecutionPreferences,
        execute: (UnsafeMutableBufferPointer<UInt8>) throws -> StdKitCallOutcome,
    ) throws -> Data {
        var budget = Retry.Budget(
            initial: initialCapacity, ceiling: execution.effectiveMaxOutputAllocation, rounds: 3,
        )
        do {
            return try Retry.drive(
                &budget,
                isRetryable: {
                    $0.code == .insufficientCapacity || $0.code == .insufficientWorkspace
                },
            ) { capacity in
                guard UInt64(capacity) <= execution.effectiveMaxOutputAllocation else {
                    throw StdKitError.resourceLimit(
                        "\(context): buffer size \(capacity) exceeds the allocation ceiling.",
                    )
                }

                let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(capacity, 1))
                var transferred = false
                defer {
                    if !transferred {
                        unsafe buffer.deallocate()
                    }
                }
                let outcome = try unsafe execute(buffer)
                _ = try check(outcome, context: context, reporting: false)
                transferred = true
                return try unsafe sinkDataTakingOwnership(
                    buffer: buffer,
                    outcome: outcome,
                    capacity: capacity,
                    context: context,
                )
            }
        } catch {
            report(error, context: context)
            throw error
        }
    }

    @unsafe
    private static func sinkDataTakingOwnership(
        buffer: UnsafeMutableBufferPointer<UInt8>,
        outcome: StdKitCallOutcome,
        capacity: Int,
        context: String,
    ) throws -> Data {
        let written = Int(clamping: outcome.responseByteLength)
        guard written <= capacity else {
            unsafe buffer.deallocate()
            throw StdKitError.invalidOutput("\(context): StdK wrote \(written) bytes, exceeding the sink capacity of \(capacity) bytes.")
        }
        guard let baseAddress = buffer.baseAddress else {
            unsafe buffer.deallocate()
            throw StdKitError.invalidOutput("\(context): StdK sink has no storage.")
        }

        return unsafe Data(
            bytesNoCopy: UnsafeMutableRawPointer(baseAddress),
            count: written,
            deallocator: .custom { pointer, _ in
                unsafe pointer.deallocate()
            },
        )
    }

    private static func plannedSize(
        plan: StdKitCallPlan,
        context: String,
        execution: StdKitExecutionPreferences,
    ) throws -> Int {
        var preflight = plan
        preflight.operation = .query
        preflight.targetCommand = plan.operation == .write ? .write : .read
        let outcome = try unsafe execute(
            plan: preflight,
            sinkBuffer: UnsafeMutableBufferPointer(start: nil, count: 0),
            includeSink: false,
            execution: execution,
            context: context,
        )
        _ = try check(outcome, context: context)
        return Int(clamping: outcome.responseByteLength)
    }

    static func runCatalog() throws -> Data {
        try StdKitABIValidator.ensure()
        return try StdKitCallExecutor.shared.submit {
            try unsafe runCatalogOnWorker()
        }
    }

    @unsafe
    private static func runCatalogOnWorker() throws -> Data {
        var budget = Retry.Budget(
            initial: catalogInitialBytes,
            ceiling: catalogCeiling,
            rounds: catalogGrowthRounds,
        )
        while true {
            let capacity = budget.current
            let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
            defer { unsafe buffer.deallocate() }

            var arena = unsafe StdKitCallArena()
            let response = unsafe arena.plainNode()
            unsafe response.pointee.bytes = buffer.baseAddress
            unsafe response.pointee.byte_capacity = UInt64(capacity)

            var envelope = unsafe stdk_call_envelope()
            unsafe envelope.structure_size = UInt32(MemoryLayout<stdk_call_envelope>.size)
            unsafe envelope.operation = stdk_id(low: 0, high: 0)
            unsafe envelope.response = unsafe response

            let status = unsafe stdk_call(&envelope)
            guard status == 0 else {
                throw StdKitError.from(status: status, context: "catalog fetch")
            }

            let length = unsafe response.pointee.byte_length
            guard length > 0, let base = buffer.baseAddress else {
                throw StdKitError.invalidOutput("StdK catalog response carried no bytes.")
            }
            guard length < UInt64(capacity) else {
                guard budget.admitsAnotherRound else {
                    throw StdKitError.resourceLimit(
                        "The StdK catalog fills the \(capacity)-byte ceiling, so its answer is truncated.",
                    )
                }

                try budget.advance(required: length + 1)
                continue
            }

            return unsafe Data(bytes: base, count: Int(clamping: length))
        }
    }

    private static func deliveryMode(
        for profile: StdKitID,
        execution: StdKitExecutionPreferences,
    ) -> UInt64 {
        if execution.deliveryMode != 0 {
            return execution.deliveryMode
        }

        return profile == .zstdProfile || profile == .xzProfile ? 1 : 0
    }

    private static func inputSize(of source: StdKitSource) -> UInt64 {
        if case let .bytes(data) = source {
            UInt64(data.count)
        } else {
            0
        }
    }

    private static func planningBound(for inputSize: UInt64, profile: StdKitID) -> UInt64? {
        switch profile {
        case .deflateProfile:
            return inputSize + 6 * (inputSize / 16_384 + 1) + 8

        case .gzipProfile:
            return inputSize + 6 * (inputSize / 16_384 + 1) + 26

        case .bzip2Profile:
            return 13 * inputSize / 4 + 16_384

        case .lzma2Profile, .lzmaProfile:
            return inputSize + inputSize / 4 + 72 * (inputSize / 2_048 + 1) + 8

        case .xzProfile:
            return inputSize + inputSize / 4 + 72 * (inputSize / 2_048 + 1) + 136

        case .zstdProfile:
            let frames = inputSize / (1 << 26) + 1
            return inputSize + 3 * (inputSize / (128 * 1_024) + frames) + 18 * frames + 8

        default:
            return nil
        }
    }
}
