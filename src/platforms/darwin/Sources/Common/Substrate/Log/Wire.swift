import Foundation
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
