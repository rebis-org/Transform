public import Foundation
import Darwin
import Dx
import Macros
import Substrate
import SwiftProtobuf

struct MemorySample: Sendable {
    let footprintBytes: UInt64
    let headroomBytes: UInt64
    let state: MemoryPressureState
    let takenAt: Date
}

enum MemoryPressureState: Int32, Sendable {
    case normal = 1
    case armed = 2
    case triggered = 3
}

struct MemoryBudget: Sendable {
    var armedFraction = 0.75
    var triggerFraction = 0.9

    func state(footprintBytes: UInt64, headroomBytes: UInt64) -> MemoryPressureState {
        guard headroomBytes > 0 else { return .normal }

        let reachable = Double(footprintBytes) + Double(headroomBytes)
        guard reachable > 0 else { return .normal }

        let consumed = Double(footprintBytes) / reachable
        if consumed >= triggerFraction { return .triggered }
        if consumed >= armedFraction { return .armed }
        return .normal
    }
}

enum MemorySampler {
    private struct TaskMemory {
        let footprintBytes: UInt64
        let limitBytes: UInt64
    }

    static func sample(budget: MemoryBudget) -> MemorySample? {
        guard let memory = read() else { return nil }

        let headroom = memory.limitBytes > 0 ? memory.limitBytes : availableHeadroom()
        return MemorySample(
            footprintBytes: memory.footprintBytes,
            headroomBytes: headroom,
            state: budget.state(
                footprintBytes: memory.footprintBytes,
                headroomBytes: headroom,
            ),
            takenAt: Date(),
        )
    }

    private static func read() -> TaskMemory? {
        var info = task_vm_info()
        var count = mach_msg_type_number_t(
            UInt32(MemoryLayout<task_vm_info>.size) / UInt32(MemoryLayout<integer_t>.size),
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                task_info_t(OpaquePointer(pointer)),
                &count,
            )
        }
        guard result == KERN_SUCCESS else { return nil }

        return TaskMemory(
            footprintBytes: info.phys_footprint,
            limitBytes: info.limit_bytes_remaining,
        )
    }

    private static func availableHeadroom() -> UInt64 {
        #if os(iOS)
            if let function = availableMemoryFunction {
                return UInt64(function())
            }
        #endif
        return 0
    }

    #if os(iOS)
        private static let availableMemoryFunction: (@convention(c) () -> Int)? = {
            guard let symbol = unsafe dlsym(
                UnsafeMutableRawPointer(bitPattern: -2),
                "os_proc_available_memory",
            ) else { return nil }

            return unsafe unsafeBitCast(symbol, to: (@convention(c) () -> Int).self)
        }()
    #endif
}

final class MemoryPressureWatcher: Sendable {
    enum Level: Sendable {
        case warning
        case critical
    }

    private let source: Locked<DispatchSource?>

    init(handler: @escaping @Sendable (Level) -> Void) {
        let box = Locked<DispatchSource?>(nil)
        source = box

        let pressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility),
        )
        guard let stored = pressure as? DispatchSource else {
            pressure.cancel()
            Logs.emit(
                "diagnostics.memoryPressure.unavailable",
                category: .diagnostics,
                level: .error,
                message: "Memory pressure source is unavailable; pressure events stay unobserved",
            )
            return
        }

        stored.setEventHandler { [pressure] in
            handler(pressure.data.contains(.critical) ? .critical : .warning)
        }
        stored.resume()
        box.withLock { $0 = stored }
    }

    func cancel() {
        source.withLock { source in
            source?.cancel()
            source = nil
        }
    }
}

struct MemoryTimelineStats: Sendable {
    var count = 0
    var peakBytes: UInt64 = 0
    var minimumHeadroom: UInt64 = 0
    var lastSampleAt: Date?
}

enum MemoryPromotion: Equatable, Sendable {
    case discard(DiscardReason)
    case promote(Cause)

    enum DiscardReason: String, Sendable {
        case cleanExit = "cleanExit"
        case staleBuild = "staleBuild"
        case noSamples = "noSamples"
        case unattributed = "unattributed"
    }

    enum Cause: Int, Sendable {
        case pressure = 1
        case trigger = 2
        case unclean = 3

        var label: String {
            String(describing: self)
        }
    }
}

struct MemoryDraftFacts: Sendable {
    let buildVersion: String
    let currentBuildVersion: String
    let hasCleanMarker: Bool
    let sampleCount: Int
    let hasPressureEvent: Bool
    let hasTriggerEvent: Bool
    let hasTerminationEvidence: Bool
}

enum MemoryPromotionRule {
    static func decision(for facts: MemoryDraftFacts) -> MemoryPromotion {
        if facts.buildVersion != facts.currentBuildVersion {
            return .discard(.staleBuild)
        }
        if facts.hasCleanMarker {
            return .discard(.cleanExit)
        }
        if facts.hasTriggerEvent {
            return .promote(.trigger)
        }
        if facts.hasPressureEvent {
            return .promote(.pressure)
        }
        if facts.sampleCount > 0 {
            return facts.hasTerminationEvidence ? .promote(.unclean) : .discard(.unattributed)
        }
        return .discard(.noSamples)
    }

    static func isInFlight(pid: Int32, startedAt: Date, now: Date, isAlive: Bool) -> Bool {
        guard pid > 0, isAlive else { return false }

        return now.timeIntervalSince(startedAt) < 60 * 60
    }
}

private let cleanExitMarker = Locked<PresenceMarker?>(nil)
private let cleanExitTrapInstalled = Locked(false)

private func writeCleanExitMarker() {
    cleanExitMarker.withLock { $0 }?.raise()
}

enum MemoryDraftLayout {
    static let schemaVersion: UInt32 = 2
    static let metadataFileName = "metadata.binpb"
    static let timelineFileName = "timeline.\(RecordFrame.streamFileExtension)"
    static let eventsFileName = "events.\(RecordFrame.streamFileExtension)"
    static let contextFileName = "context.binpb"
    static let draftPrefix = "draft-"

    static var root: URL {
        DiagnosticsContainer.directory("memory")
    }
}

extension MemoryDraftLayout {
    struct Locations: Sendable {
        let directory: URL

        var metadata: URL { directory.file(MemoryDraftLayout.metadataFileName) }
        var timeline: URL { directory.file(MemoryDraftLayout.timelineFileName) }
        var events: URL { directory.file(MemoryDraftLayout.eventsFileName) }
        var context: URL { directory.file(MemoryDraftLayout.contextFileName) }
    }
}

extension MemoryPressureState {
    var protobuf: MemoryState {
        MemoryState(rawValue: Int(rawValue)) ?? .unspecified
    }
}

extension MemoryUse {
    init(sample: MemorySample) {
        self.init()
        footprintBytes = sample.footprintBytes
        headroomBytes = sample.headroomBytes
    }
}

extension MemoryTimelineRow {
    init(sample: MemorySample) {
        self.init()
        at = .init(date: sample.takenAt)
        use = .init(sample: sample)
        state = sample.state.protobuf
    }
}

extension MemoryEventRecord {
    static func start(at: Date) -> Self {
        var record = stamped(at: at)
        record.start = .init()
        return record
    }

    static func clean(at: Date) -> Self {
        var record = stamped(at: at)
        record.clean = .init()
        return record
    }

    static func pressure(at: Date, level: Pressure.Level, use: MemoryUse) -> Self {
        var record = stamped(at: at)
        var pressure = Pressure()
        pressure.level = level
        pressure.use = use
        record.pressure = pressure
        return record
    }

    static func trigger(at: Date, state: MemoryState, use: MemoryUse) -> Self {
        var record = stamped(at: at)
        record.trigger = transition(state: state, use: use)
        return record
    }

    static func snapshot(at: Date, state: MemoryState, use: MemoryUse) -> Self {
        var record = stamped(at: at)
        record.snapshot = transition(state: state, use: use)
        return record
    }

    static func transition(of sample: MemorySample, at date: Date) -> Self {
        if sample.state == .triggered {
            trigger(at: date, state: sample.state.protobuf, use: MemoryUse(sample: sample))
        } else {
            snapshot(at: date, state: sample.state.protobuf, use: MemoryUse(sample: sample))
        }
    }

    private static func stamped(at: Date) -> Self {
        var record = Self()
        record.at = .init(date: at)
        return record
    }

    private static func transition(state: MemoryState, use: MemoryUse) -> Transition {
        var transition = Transition()
        transition.state = state
        transition.use = use
        return transition
    }
}

extension MemoryDraft {
    init(process: ProcessIdentity, role: MemoryRole, startedAt: Date) {
        self.init()
        schemaVersion = MemoryDraftLayout.schemaVersion
        self.process = process
        self.role = role
        self.startedAt = .init(date: startedAt)
    }
}

extension MemoryCause {
    init(_ cause: MemoryPromotion.Cause) {
        self = MemoryCause(rawValue: cause.rawValue) ?? .unspecified
    }
}

final class MemoryDraftWriter: Sendable {
    private enum Stream: Hashable, Sendable {
        case timeline
        case events
    }

    private struct Streams: Sendable {
        var handles: [Stream: FileHandle] = [:]
        var isClosed = false
    }

    private let locations: MemoryDraftLayout.Locations
    private let streams = Locked(Streams())

    var directory: URL {
        locations.directory
    }

    init(locations: MemoryDraftLayout.Locations) {
        self.locations = locations
    }

    static func create(role: MemoryRole, startedAt: Date) throws -> MemoryDraftWriter {
        let identity = ProcessIdentity.current
        let directory = MemoryDraftLayout.root.folder(
            "\(MemoryDraftLayout.draftPrefix)\(identity.directoryComponent)-\(getpid())-\(Int(startedAt.timeIntervalSince1970))",
        )
        try DiagnosticsContainer.ensure(directory)
        let locations = MemoryDraftLayout.Locations(directory: directory)
        for url in [locations.timeline, locations.events, locations.context] {
            FileTree.remove(url)
        }
        let metadata = MemoryDraft(process: identity, role: role, startedAt: startedAt)
        try metadata.writeAtomically(to: locations.metadata)
        return MemoryDraftWriter(locations: locations)
    }

    func append(_ row: MemoryTimelineRow) {
        write(row, to: .timeline)
    }

    func append(_ event: MemoryEventRecord) {
        write(event, to: .events)
    }

    func writeContext(_ context: [String: Int64]) {
        var built = MemoryContext()
        built.counters = context
        let document = built
        streams.withLock { streams in
            guard !streams.isClosed else { return }

            try? document.writeAtomically(to: locations.context)
        }
    }

    func close() {
        streams.withLock { streams in
            streams.isClosed = true
            for handle in streams.handles.values {
                try? handle.close()
            }
            streams.handles.removeAll()
        }
    }

    private func write(_ message: some Message, to stream: Stream) {
        guard let body = try? message.serializedData(),
              let frame = try? RecordFrame.wrap(body)
        else { return }

        streams.withLock { streams in
            guard !streams.isClosed else { return }

            if streams.handles[stream] == nil {
                streams.handles[stream] = Self.open(url(for: stream))
            }
            guard let handle = streams.handles[stream] else { return }

            do {
                try handle.write(contentsOf: frame)
            } catch {
                try? handle.close()
                streams.handles[stream] = nil
            }
        }
    }

    private func url(for stream: Stream) -> URL {
        switch stream {
        case .timeline:
            locations.timeline

        case .events:
            locations.events
        }
    }

    private static func open(_ url: URL) -> FileHandle? {
        let descriptor = unsafe Darwin.open(
            url.fileSystemPath,
            O_WRONLY | O_CREAT | O_APPEND,
            0o600,
        )
        guard descriptor >= 0 else { return nil }

        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}

struct MemoryDraftSnapshot {
    let directory: URL
    let metadata: MemoryDraft
    let stats: MemoryTimelineStats
}

enum MemoryDraftStore {
    private static let draftLifetime: TimeInterval = 7 * 24 * 60 * 60

    static func drafts() -> [URL] {
        StaleFiles.remove(
            in: MemoryDraftLayout.root,
            matchingPrefix: MemoryDraftLayout.draftPrefix,
            olderThan: Date(timeIntervalSinceNow: -draftLifetime),
            directoriesOnly: true,
        )
        return FileTree.directories(in: MemoryDraftLayout.root).filter {
            $0.lastPathComponent.hasPrefix(MemoryDraftLayout.draftPrefix)
        }
    }

    static func metadata(at draft: URL) -> MemoryDraft? {
        FileTree.read(
            MemoryDraft.self,
            at: MemoryDraftLayout.Locations(directory: draft).metadata,
        )
    }

    static func snapshot(at draft: URL) -> MemoryDraftSnapshot? {
        guard let metadata = metadata(at: draft) else { return nil }

        return MemoryDraftSnapshot(
            directory: draft,
            metadata: metadata,
            stats: timelineStats(at: draft),
        )
    }

    static func facts(
        of snapshot: MemoryDraftSnapshot,
        currentBuild: String,
        hasTerminationEvidence: Bool,
    ) -> MemoryDraftFacts {
        let locations = MemoryDraftLayout.Locations(directory: snapshot.directory)
        let events = eventFacts(at: locations.events)
        return MemoryDraftFacts(
            buildVersion: snapshot.metadata.process.buildVersion,
            currentBuildVersion: currentBuild,
            hasCleanMarker: PresenceMarker.cleanExit(in: snapshot.directory).isRaised,
            sampleCount: snapshot.stats.count,
            hasPressureEvent: events.pressure,
            hasTriggerEvent: events.trigger,
            hasTerminationEvidence: hasTerminationEvidence,
        )
    }

    @discardableResult
    static func promote(
        _ snapshot: MemoryDraftSnapshot,
        cause: MemoryPromotion.Cause,
        attribution: TerminationAttribution?,
    ) -> URL? {
        let endedAt = snapshot.stats.lastSampleAt ?? Date()
        var evidence = MemoryEvidence()
        evidence.role = snapshot.metadata.role
        evidence.startedAt = snapshot.metadata.startedAt
        evidence.endedAt = .init(date: endedAt)
        evidence.cause = MemoryCause(cause)
        if let attribution {
            evidence.attribution = attribution.reason
            if let processName = attribution.processName {
                evidence.sourceProcess = processName
            }
        }
        evidence.sampleCount = UInt32(clamping: snapshot.stats.count)
        evidence.peakFootprintBytes = snapshot.stats.peakBytes
        evidence.minimumHeadroomBytes = snapshot.stats.minimumHeadroom

        var body = ReportBody()
        body.memory = evidence

        let entry = ReportCatalog.adopt(
            directory: snapshot.directory,
            kind: .memory,
            source: "memory-recorder",
            summary: "memory \(cause.label), peak \(evidence.peakFootprintBytes) bytes",
            process: snapshot.metadata.process,
            capturedAt: endedAt,
            body: body,
        )
        if let entry {
            FileTree.remove(
                MemoryDraftLayout.Locations(directory: entry.directory).metadata,
            )
        }
        return entry?.directory
    }

    static func discard(_ draft: URL) {
        FileTree.remove(draft)
    }

    static func discardDrafts() {
        for draft in drafts() {
            discard(draft)
        }
    }

    static func markClean(_ draft: URL) {
        PresenceMarker.cleanExit(in: draft).raise()
    }

    static func timelineStats(at draft: URL) -> MemoryTimelineStats {
        guard var frames = RecordFrameReader(
            contentsOf: MemoryDraftLayout.Locations(directory: draft).timeline,
        ) else { return MemoryTimelineStats() }

        var stats = MemoryTimelineStats()
        while let row = frames.next(MemoryTimelineRow.self) {
            stats.count += 1
            stats.peakBytes = max(stats.peakBytes, row.use.footprintBytes)
            let headroom = row.use.headroomBytes
            if headroom > 0 {
                stats.minimumHeadroom = stats.minimumHeadroom == 0
                    ? headroom
                    : min(stats.minimumHeadroom, headroom)
            }
            stats.lastSampleAt = row.at.date
        }
        return stats
    }

    private static func eventFacts(at url: URL) -> (pressure: Bool, trigger: Bool) {
        guard var frames = RecordFrameReader(contentsOf: url) else { return (false, false) }

        var pressure = false
        var trigger = false
        while let record = frames.next(MemoryEventRecord.self) {
            switch record.event {
            case .pressure:
                pressure = true

            case .trigger:
                trigger = true

            default:
                break
            }
        }
        return (pressure, trigger)
    }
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
            writer.append(MemoryEventRecord.transition(of: sample, at: Date()))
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
        cleanExitMarker.withLock { $0 = nil }
        return taken
    }

    private static func armExitTrap(for directory: URL) {
        cleanExitMarker.withLock { $0 = PresenceMarker.cleanExit(in: directory) }

        let first = cleanExitTrapInstalled.withLock { installed -> Bool in
            guard !installed else { return false }

            installed = true
            return true
        }
        guard first else { return }

        atexit(writeCleanExitMarker)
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
