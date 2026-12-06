public import Foundation
import Darwin
import Dx
import Substrate
import SwiftProtobuf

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
    let directory: URL
    private let timelineURL: URL
    private let eventsURL: URL

    private struct Streams: Sendable {
        var timeline: FileHandle?
        var events: FileHandle?
        var isClosed = false
    }

    private let streams = Locked(Streams())

    init(directory: URL) {
        self.directory = directory
        timelineURL = directory.appending(
            path: MemoryDraftLayout.timelineFileName,
            directoryHint: .notDirectory,
        )
        eventsURL = directory.appending(
            path: MemoryDraftLayout.eventsFileName,
            directoryHint: .notDirectory,
        )
    }

    static func create(role: MemoryRole, startedAt: Date) throws -> MemoryDraftWriter {
        let identity = ProcessIdentity.current
        let directory = MemoryDraftLayout.root.appending(
            path: "\(MemoryDraftLayout.draftPrefix)\(identity.directoryComponent)-\(getpid())-\(Int(startedAt.timeIntervalSince1970))",
            directoryHint: .isDirectory,
        )
        try DiagnosticsContainer.ensure(directory)
        for name in [
            MemoryDraftLayout.timelineFileName,
            MemoryDraftLayout.eventsFileName,
            MemoryDraftLayout.contextFileName,
        ] {
            FileTree.remove(directory.appending(path: name, directoryHint: .notDirectory))
        }
        let metadata = MemoryDraft(process: identity, role: role, startedAt: startedAt)
        try metadata.writeAtomically(
            to: directory.appending(
                path: MemoryDraftLayout.metadataFileName,
                directoryHint: .notDirectory,
            ),
        )
        return MemoryDraftWriter(directory: directory)
    }

    private enum Stream: Sendable {
        case timeline
        case events
    }

    func append(_ row: MemoryTimelineRow) {
        write(row, to: .timeline, url: timelineURL)
    }

    func append(_ event: MemoryEventRecord) {
        write(event, to: .events, url: eventsURL)
    }

    func writeContext(_ context: [String: Int64]) {
        var built = MemoryContext()
        built.counters = context
        let document = built
        let url = directory.appending(
            path: MemoryDraftLayout.contextFileName,
            directoryHint: .notDirectory,
        )
        streams.withLock { streams in
            guard !streams.isClosed else { return }

            try? document.writeAtomically(to: url)
        }
    }

    func close() {
        streams.withLock { streams in
            streams.isClosed = true
            try? streams.timeline?.close()
            try? streams.events?.close()
            streams.timeline = nil
            streams.events = nil
        }
    }

    private func write(
        _ message: some Message,
        to stream: Stream,
        url: URL,
    ) {
        guard let body = try? message.serializedData(),
              let frame = try? RecordFrame.wrap(body)
        else { return }

        streams.withLock { streams in
            guard !streams.isClosed else { return }

            let handle: FileHandle?
            switch stream {
            case .timeline:
                if streams.timeline == nil {
                    streams.timeline = Self.open(url)
                }
                handle = streams.timeline

            case .events:
                if streams.events == nil {
                    streams.events = Self.open(url)
                }
                handle = streams.events
            }
            guard let handle else { return }

            do {
                try handle.write(contentsOf: frame)
            } catch {
                try? handle.close()
                switch stream {
                case .timeline:
                    streams.timeline = nil

                case .events:
                    streams.events = nil
                }
            }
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
        try? MemoryDraft(
            serializedBytesAt: draft.appending(
                path: MemoryDraftLayout.metadataFileName,
                directoryHint: .notDirectory,
            ),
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
        let events = eventFacts(
            at: snapshot.directory.appending(
                path: MemoryDraftLayout.eventsFileName,
                directoryHint: .notDirectory,
            ),
        )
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
                entry.directory.appending(
                    path: MemoryDraftLayout.metadataFileName,
                    directoryHint: .notDirectory,
                ),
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
            contentsOf: draft.appending(
                path: MemoryDraftLayout.timelineFileName,
                directoryHint: .notDirectory,
            ),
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
