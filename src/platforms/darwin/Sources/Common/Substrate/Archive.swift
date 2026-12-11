public import Foundation
import Macros
import OSLog
import SwiftProtobuf

struct Tail: Codable, Sendable {
    static let marker = " [LogKit:v2] "

    let file: String
    let function: String
    let line: UInt32
    let event: String
    let level: String?
    let fields: Fields
    let span: String?

    init(event: Event) {
        file = Redactor.maskedLocation(event.location.projectedFile)
        function = event.location.function
        line = event.location.line
        self.event = event.name
        level = event.level.name
        fields = Redactor.redact(event.fields)
        span = event.span?.id
    }

    func encoded() -> String {
        guard let data = try? sharedEncoder.withLock({ try $0.encode(self) }),
              let json = String(data: data, encoding: .utf8)
        else { return "" }

        return Self.marker + json
    }

    static func split(_ message: String) -> (body: String, tail: Self?) {
        guard let range = message.range(of: marker, options: .backwards),
              let data = message[range.upperBound...].data(using: .utf8),
              let tail = try? sharedDecoder.withLock({ try $0.decode(Self.self, from: data) })
        else {
            return (message, nil)
        }

        return (String(message[..<range.lowerBound]), tail)
    }
}

private let sharedEncoder = Locked(makeEncoder())
private let sharedDecoder = Locked(JSONDecoder())

private func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}

extension LogEvent.Level {
    init(_ level: Level) {
        self = LogEvent.Level(rawValue: level.severity + 1) ?? .unspecified
    }

    var level: Level? {
        guard rawValue > 0 else { return nil }

        let index = rawValue - 1
        guard Level.allCases.indices.contains(index) else { return nil }

        return Level.allCases[index]
    }
}

extension LogFieldValue {
    init(_ value: FieldValue) {
        self.init()
        switch value {
        case let .text(text):
            self.text = text

        case let .integer(integer):
            self.integer = integer

        case let .real(real):
            self.real = real

        case let .flag(flag):
            self.flag = flag

        case .privateText, .secret:
            text = "<redacted>"
        }
    }

    var fieldValue: FieldValue? {
        switch value {
        case let .text(text):
            .text(text)

        case let .integer(integer):
            .integer(integer)

        case let .real(real):
            .real(real)

        case let .flag(flag):
            .flag(flag)

        case nil:
            nil
        }
    }
}

extension Fields {
    var wireValues: [String: LogFieldValue] {
        Redactor.redact(self).mapValues(LogFieldValue.init)
    }
}

extension LogRecord {
    public init(_ entry: LogEntry) {
        self.init()
        subsystem = entry.identity.subsystem
        process = entry.process ?? ProcessInfo.processInfo.processName
        pid = Int32(clamping: entry.pid ?? Int(ProcessInfo.processInfo.processIdentifier))

        var event = LogEvent()
        event.at = .init(roundingTimeIntervalSince1970: entry.epochSeconds)
        event.category = entry.identity.category
        if let name = entry.event { event.name = name }
        event.level = entry.level.map(LogEvent.Level.init) ?? .unspecified
        event.message = Redactor.scrub(entry.message)
        event.fields = entry.fields?.wireValues ?? [:]
        if let span = entry.span { event.span = span }
        if entry.file != nil || entry.function != nil || entry.line != nil {
            var source = SourcePosition()
            if let file = entry.file { source.file = Redactor.maskedLocation(file) }
            if let function = entry.function { source.function = function }
            if let line = entry.line { source.line = line }
            event.source = source
        }
        self.event = event
    }

    public init(_ record: borrowing Record) {
        self.init(
            LogEntry(
                epochSeconds: record.timestamp,
                identity: record.identity,
                level: record.event.level,
                message: record.event.renderedMessage,
                process: nil,
                pid: nil,
                event: record.event.name,
                fields: record.event.fields,
                span: record.event.span?.id,
                file: record.event.location.projectedFile,
                function: record.event.location.function,
                line: record.event.location.line,
            ),
        )
    }

    public func entry() -> LogEntry {
        let source = event.hasSource ? event.source : nil
        return LogEntry(
            epochSeconds: event.at.timeIntervalSince1970,
            identity: Identity(subsystem: subsystem, category: event.category),
            level: event.level.level,
            message: event.message,
            process: process,
            pid: Int(pid),
            event: event.hasName ? event.name : nil,
            fields: event.fields.isEmpty ? nil : event.fields.compactMapValues { $0.fieldValue },
            span: event.hasSpan ? event.span : nil,
            file: source?.hasFile == true ? source?.file : nil,
            function: source?.hasFunction == true ? source?.function : nil,
            line: source?.hasLine == true ? source?.line : nil,
        )
    }

    public func jsonText() throws -> String {
        try jsonString()
    }
}

public enum LogFiles {
    public static let fileExtension = RecordFrame.streamFileExtension

    public struct Policy: Sendable {
        public var retentionHours: Int
        public var maximumBytes: UInt64

        public init(retentionHours: Int = 24, maximumBytes: UInt64 = 50 << 20) {
            self.retentionHours = max(1, retentionHours)
            self.maximumBytes = maximumBytes
        }
    }

    private struct Writer: Sendable {
        let handle: FileHandle
        var bytes: UInt64
    }

    private static let writer = Locked<Writer?>(nil)

    public static func attach(
        directory: URL,
        policy: Policy = Policy(),
        processName: String = ProcessInfo.processInfo.processName,
    ) {
        writer.withLock { current in
            guard current == nil else { return }

            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                prune(directory: directory, policy: policy)

                let url = directory.appending(
                    path: fileName(processName: processName),
                    directoryHint: .notDirectory,
                )
                guard FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600],
                ) else { return }

                current = try Writer(handle: FileHandle(forWritingTo: url), bytes: 0)
            } catch {
                current = nil
            }
        }
    }

    public static func detach() {
        writer.withLock { current in
            try? current?.handle.close()
            current = nil
        }
    }

    static func append(_ record: borrowing Record) {
        writer.withLock { current in
            guard var state = current,
                  let body = try? LogRecord(record).serializedData(),
                  let data = try? RecordFrame.wrap(body)
            else { return }

            do {
                try state.handle.write(contentsOf: data)
                state.bytes += UInt64(data.count)
                current = state
            } catch {
                try? state.handle.close()
                current = nil
            }
        }
    }

    private struct Survivor {
        let url: URL
        let modified: Date
        let bytes: UInt64
    }

    private static func prune(directory: URL, policy: Policy) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(policy.retentionHours) * 3_600)
        var survivors: [Survivor] = []

        for file in files where file.pathExtension == fileExtension {
            let values = try? file.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast
            let bytes = UInt64(values?.fileSize ?? 0)
            if modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            } else {
                survivors.append(Survivor(url: file, modified: modified, bytes: bytes))
            }
        }

        var total = survivors.reduce(UInt64(0)) { $0 + $1.bytes }
        for entry in survivors.sorted(by: { $0.modified < $1.modified }) {
            guard total > policy.maximumBytes else { break }

            try? FileManager.default.removeItem(at: entry.url)
            total -= min(total, entry.bytes)
        }
    }

    private static func fileName(processName: String) -> String {
        let safeName = processName.replacing("/", with: "_")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = formatter.string(from: Date())
        return "\(safeName)-\(stamp)-\(ProcessInfo.processInfo.processIdentifier).\(fileExtension)"
    }
}

@MemberwiseInit
public struct LogSource: Sendable {
    private let entries: @Sendable (Query) async throws -> [LogEntry]

    public func entries(matching query: Query) async throws -> [LogEntry] {
        try await entries(query)
    }
}

extension LogSource {
    public static func osLogStore() -> LogSource {
        LogSource { query in
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position =
                query.startEpochSeconds.map { store.position(date: Date(timeIntervalSince1970: $0)) }
                    ?? store.position(timeIntervalSinceLatestBoot: 0)

            let predicates = [
                query.identity.flatMap {
                    $0.subsystem.isEmpty ? nil : NSPredicate(format: "subsystem == %@", $0.subsystem)
                },
                query.identity.flatMap {
                    $0.category.isEmpty ? nil : NSPredicate(format: "category == %@", $0.category)
                },
                query.level.map { NSPredicate(format: "messageType == %@", $0.messageType) },
            ].compactMap(\.self)
            let predicate =
                predicates.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)

            var result: [LogEntry] = []
            result.reserveCapacity(min(query.maximumEntries, 1_024))

            for entry in try store.getEntries(at: position, matching: predicate) {
                try Task.checkCancellation()
                guard result.count < query.maximumEntries else { break }
                guard let log = entry as? OSLogEntryLog else { continue }

                if let end = query.endEpochSeconds, log.date.timeIntervalSince1970 > end {
                    break
                }
                let split = Tail.split(log.composedMessage)
                result.append(
                    LogEntry(
                        epochSeconds: log.date.timeIntervalSince1970,
                        identity: Identity(subsystem: log.subsystem, category: log.category),
                        level: split.tail?.level.flatMap(Level.init(rawValue:))
                            ?? Level(osLogLevel: log.level),
                        message: split.body,
                        process: log.process,
                        pid: Int(log.processIdentifier),
                        event: split.tail?.event,
                        fields: split.tail?.fields,
                        span: split.tail?.span,
                        file: split.tail?.file,
                        function: split.tail?.function,
                        line: split.tail?.line,
                    ),
                )
            }
            return result
        }
    }

    public static func persisted(directory: URL) -> LogSource {
        LogSource { query in
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
            ) else { return [] }

            var result: [LogEntry] = []

            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where file.pathExtension == LogFiles.fileExtension {
                try Task.checkCancellation()
                guard var frames = RecordFrameReader(contentsOf: file) else { continue }

                while let decoded = frames.next(LogRecord.self) {
                    let entry = decoded.entry()
                    guard query.matches(entry) else { continue }

                    if let end = query.endEpochSeconds, entry.epochSeconds > end { break }
                    result.append(entry)
                }
            }

            return Array(
                result
                    .sorted { $0.epochSeconds < $1.epochSeconds }
                    .prefix(query.maximumEntries),
            )
        }
    }

    public static func persistedThenSystem(directory: URL) -> LogSource {
        LogSource { query in
            let persistedEntries = try await persisted(directory: directory).entries(matching: query)
            let coveredProcesses = Set(persistedEntries.compactMap(\.process))
            let persistedStart = persistedEntries.first?.epochSeconds

            let systemEntries = try await osLogStore().entries(matching: query)
            let supplement = systemEntries.filter { entry in
                guard let process = entry.process, coveredProcesses.contains(process),
                      let persistedStart
                else { return true }

                return entry.epochSeconds < persistedStart
            }

            return Array(
                (persistedEntries + supplement)
                    .sorted { $0.epochSeconds < $1.epochSeconds }
                    .prefix(query.maximumEntries),
            )
        }
    }
}

public struct JSONLineSink: ~Copyable {
    private var sink: FileSink

    public init(file: File) throws(FileSystemError) {
        sink = try FileSink(file: file)
    }

    public init(url: URL) throws(FileSystemError) {
        guard let path = Path(url: url) else {
            throw FileSystemError(
                "open", url.absoluteString,
                cause: "the URL does not name an absolute file path",
            )
        }

        try self.init(file: File(path: path, volume: FoundationVolume()))
    }

    @discardableResult
    public func write(_ record: LogRecord) throws -> Int {
        var data = try Data(record.jsonText().utf8)

        data.append(0x0A)
        try sink.write(data)
        return data.count
    }

    public consuming func close() throws(FileSystemError) {
        try sink.close()
    }
}
