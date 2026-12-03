public import Foundation
import Macros
import OSLog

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
