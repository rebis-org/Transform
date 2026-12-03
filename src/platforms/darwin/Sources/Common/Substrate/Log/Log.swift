public import Foundation
import os
import SwiftProtobuf

extension DiagnosticTail {
    public static let maximumRecords = 16
}

public final class Log: Sendable {
    public static let shared = Log()

    public let subsystem: String
    public let meters: Meters
    public let ledger: Ledger

    private let now: @Sendable () -> Date
    private let memory: Locked<Ring>
    private let census = Locked(EventCensus())
    private let loggers = Locked([Identity: os.Logger]())
    private let subscribers = Locked([UUID: AsyncStream<StreamItem>.Continuation]())

    public init(
        subsystem: String = "dev.rebis.transform",
        meters: Meters = Meters(),
        memoryCapacity: Int = 2_048,
        now: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.subsystem = subsystem
        self.meters = meters
        ledger = Ledger(meters: meters)
        self.now = now
        memory = Locked(Ring(capacity: memoryCapacity))
    }

    public func identity(_ category: LogCategory) -> Identity {
        Identity(subsystem: subsystem, category: category.rawValue)
    }

    public func emit(
        _ name: String,
        category: LogCategory,
        level: Level = .notice,
        message: @autoclosure () -> String = "",
        fields: Fields = [:],
        error: any Error? = nil,
        location: Location = Location(),
    ) {
        let messageText = message()
        var allFields = fields
        var body = messageText.isEmpty ? name : messageText
        if let error {
            let snapshot = ErrorSnapshot(error: error)
            allFields.merge(snapshot.facts) { _, new in new }
            body += "\n\(snapshot.chainDescription)"
        }
        emit(
            Event(
                name: name,
                level: level,
                message: body,
                fields: allFields,
                location: location,
                span: SpanRef.current,
            ),
            category: category,
        )
    }

    public func emit(_ event: Event, category: LogCategory) {
        let safe = Redactor.redact(event)
        let record = Record(timestamp: now().timeIntervalSince1970, identity: identity(category), event: safe)
        census.withLock { $0.count(safe, category: category) }
        memory.withLock { $0.append(record) }
        write(record)
        fanOut(record)
    }

    public func records(matching query: Query = Query()) -> [Record] {
        memory.withLock { ring in
            Array(ring.entries.filter(query.matches).suffix(query.maximumEntries))
        }
    }

    public func diagnosticTail(maximumRecords: Int = DiagnosticTail.maximumRecords) -> DiagnosticTail {
        memory.withLock { ring in
            let entries = ring.entries
            let records = Array(entries.suffix(max(0, maximumRecords)))
                .map { LogRecord($0).event }
            var open: [String: OpenSpan] = [:]
            for entry in entries {
                guard let span = entry.event.span else { continue }

                if entry.event.name == SpanRef.beginName {
                    var stored = OpenSpan()
                    stored.id = span.id
                    stored.name = span.name
                    stored.at = .init(roundingTimeIntervalSince1970: entry.timestamp)
                    open[span.id] = stored
                } else if entry.event.name == SpanRef.endName {
                    open.removeValue(forKey: span.id)
                }
            }
            let spans = Array(
                open.values
                    .sorted { $0.at.timeIntervalSince1970 < $1.at.timeIntervalSince1970 }
                    .prefix(max(0, maximumRecords)),
            )
            var tail = DiagnosticTail()
            tail.records = records
            tail.openSpans = spans
            return tail
        }
    }

    public func statistics() -> Statistics {
        Statistics(
            meters: meters.snapshot(),
            events: census.withLock { $0 },
            operations: ledger.history(),
        )
    }

    public func subscribe(replay: Int = 256, buffering: Int = 64) -> AsyncStream<StreamItem> {
        let subscribers = subscribers
        return AsyncStream(
            StreamItem.self,
            bufferingPolicy: .bufferingOldest(max(buffering, replay + 1)),
        ) { continuation in
            let id = UUID()
            subscribers.withLock { subscribers in
                continuation.yield(.reset)
                for record in records(matching: Query(maximumEntries: replay)) {
                    continuation.yield(.record(record))
                }
                subscribers[id] = continuation
            }
            continuation.onTermination = { _ in
                subscribers.withLock { _ = $0.removeValue(forKey: id) }
            }
        }
    }

    private func fanOut(_ record: Record) {
        let continuations = subscribers.withLock { Array($0.values) }
        for continuation in continuations {
            continuation.yield(.record(record))
        }
    }

    public func boot() {
        let bundleInfo = Bundle.main.infoDictionary
        let app = (bundleInfo?["CFBundleName"] as? String) ?? ProcessInfo.processInfo.processName
        let marketingVersion = (bundleInfo?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (bundleInfo?["CFBundleVersion"] as? String) ?? "?"
        emit(
            "app.launch",
            category: .launch,
            level: .notice,
            message: "\(app) launched",
            fields: [
                "app": .text(app),
                "version": .text("\(marketingVersion) (\(build))"),
            ],
        )
    }

    private func write(_ record: borrowing Record) {
        let identity = record.identity
        let logger = loggers.cached(identity) { _ in
            os.Logger(subsystem: identity.subsystem, category: identity.category)
        }
        let tail = Tail(event: record.event).encoded()
        let body = record.event.renderedMessage
        logger.log(
            level: record.event.level.osType,
            "\(body, privacy: .public)\(tail, privacy: .public)",
        )
        LogFiles.append(record)
    }
}

public enum StreamItem: Sendable {
    case reset
    case record(Record)
}

extension ErrorSnapshot {
    public var facts: Fields {
        var fields: Fields = [
            "error.type": .text(typeName),
            "error.kind": .text(kindName),
            "error.description": .text(localizedDescription),
            "error.depth": .integer(Int64(depth)),
        ]
        if let caseName {
            fields["error.case"] = .text(caseName)
        }
        return fields
    }
}

private struct Ring: Sendable {
    let capacity: Int
    private var storage: [Record] = []
    private var head = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    mutating func append(_ record: Record) {
        guard storage.count >= capacity else {
            storage.append(record)
            return
        }

        storage[head] = record
        head = (head + 1) % capacity
    }

    var entries: [Record] {
        guard head > 0 else { return storage }

        return Array(storage[head...]) + Array(storage[..<head])
    }
}
