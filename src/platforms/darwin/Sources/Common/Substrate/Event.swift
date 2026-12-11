public import Foundation
import Macros
import OSLog

public struct Identity: Sendable, Hashable {
    public let subsystem: String
    public let category: String

    public init(subsystem: String, category: String) {
        self.subsystem = subsystem.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = category.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MemberwiseInit(access: "private")
public struct Level: Sendable, Hashable, Comparable, Codable, CaseIterable, RawRepresentable {
    public let rawValue: String
    public let severity: Int

    private let storage: Storage

    private enum Storage: String, Sendable, Hashable {
        case debug = "debug"
        case info = "info"
        case `default` = "default"
        case error = "error"
        case fault = "fault"

        var osType: OSLogType {
            switch self {
            case .debug:
                .debug

            case .info:
                .info

            case .default:
                .default

            case .error:
                .error

            case .fault:
                .fault
            }
        }
    }

    public static let trace = Self(rawValue: "trace", severity: 0, storage: .debug)
    public static let debug = Self(rawValue: "debug", severity: 1, storage: .debug)
    public static let info = Self(rawValue: "info", severity: 2, storage: .info)
    public static let notice = Self(rawValue: "notice", severity: 3, storage: .default)
    public static let warning = Self(rawValue: "warning", severity: 4, storage: .default)
    public static let error = Self(rawValue: "error", severity: 5, storage: .error)
    public static let fault = Self(rawValue: "fault", severity: 6, storage: .fault)

    public static let allCases: [Self] = [
        .trace, .debug, .info, .notice, .warning, .error, .fault,
    ]

    private static let byRawValue = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) },
    )

    public init?(rawValue: String) {
        guard let level = Self.byRawValue[rawValue] else { return nil }

        self = level
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let level = Self(rawValue: text) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown log level: \(text)",
            )
        }

        self = level
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var name: String {
        rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.severity < rhs.severity
    }

    var osType: OSLogType {
        storage.osType
    }

    var messageType: String {
        storage.rawValue
    }

    init?(osLogLevel: OSLogEntryLog.Level) {
        switch osLogLevel {
        case .debug:
            self = .debug

        case .info:
            self = .info

        case .notice:
            self = .notice

        case .error:
            self = .error

        case .fault:
            self = .fault

        default:
            return nil
        }
    }
}

public enum LogCategory: String, Sendable, CaseIterable, Codable {
    case app = "app"
    case browser = "browser"
    case engine = "engine"
    case operations = "operations"
    case sandbox = "sandbox"
    case ipc = "ipc"
    case onboarding = "onboarding"
    case diagnostics = "diagnostics"
    case extensions = "extensions"
    case contract = "contract"
    case launch = "launch"
    case mods = "mods"
}

public struct Location: Sendable {
    // periphery:ignore
    public let fileID: String
    public let filePath: String
    public let function: String
    public let line: UInt32

    public init(
        fileID: String = #fileID,
        filePath: String = #filePath,
        function: String = #function,
        line: UInt32 = #line,
    ) {
        self.fileID = fileID
        self.filePath = filePath
        self.function = function
        self.line = line
    }

    public var projectedFile: String {
        #if DEBUG
            filePath
        #else
            fileID
        #endif
    }
}

public enum FieldValue: Sendable, Hashable, Codable,
    ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    case text(String)
    case integer(Int64)
    case real(Double)
    case flag(Bool)
    case privateText(String)
    case secret

    public init(stringLiteral value: String) {
        self = .text(value)
    }

    public init(integerLiteral value: Int) {
        self = .integer(Int64(value))
    }

    public init(floatLiteral value: Double) {
        self = .real(value)
    }

    public init(booleanLiteral value: Bool) {
        self = .flag(value)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let integer = try? container.decode(Int64.self) {
            self = .integer(integer)
        } else if let real = try? container.decode(Double.self) {
            self = .real(real)
        } else if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Field value is not a scalar",
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .text(value):
            try container.encode(value)

        case let .integer(value):
            try container.encode(value)

        case let .real(value):
            try container.encode(value)

        case let .flag(value):
            try container.encode(value)

        case .privateText, .secret:
            try container.encode("<redacted>")
        }
    }

    var publicValue: Self? {
        switch self {
        case .secret:
            nil

        case .privateText:
            .text("<private>")

        case .flag, .integer, .real, .text:
            self
        }
    }

    public var text: String {
        switch self {
        case let .text(value):
            value

        case let .integer(value):
            String(value)

        case let .real(value):
            String(value)

        case let .flag(value):
            String(value)

        case .privateText, .secret:
            "<redacted>"
        }
    }
}

public typealias Fields = [String: FieldValue]

extension Fields {
    var ordered: [(key: String, value: FieldValue)] {
        sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
    }
}

@MemberwiseInit
public struct SpanRef: Sendable, Hashable, Codable {
    public let id: String
    public let name: String

    @TaskLocal public static var current: Self?
}

extension SpanRef {
    static let beginName = "span.begin"
    static let endName = "span.end"

    enum Key {
        static let name = "span.name"
        static let outcome = "span.outcome"
        static let seconds = "span.seconds"
    }
}

@MemberwiseInit
public struct Event: Sendable {
    public let name: String
    public let level: Level
    public private(set) var message: String = ""
    public private(set) var fields: Fields = [:]
    public private(set) var location: Location = .init()
    public private(set) var span: SpanRef?

    public var renderedMessage: String {
        if message.isEmpty { name } else { message }
    }
}

@MemberwiseInit
public struct Record: Sendable {
    public let timestamp: TimeInterval
    public let identity: Identity
    public let event: Event
}

public struct Query: Sendable {
    public let identity: Identity?
    public let level: Level?
    public let startEpochSeconds: Double?
    public let endEpochSeconds: Double?

    public var maximumEntries: Int {
        didSet { maximumEntries = max(0, maximumEntries) }
    }

    public init(
        identity: Identity? = nil,
        level: Level? = nil,
        startEpochSeconds: Double? = nil,
        endEpochSeconds: Double? = nil,
        maximumEntries: Int = 1_000,
    ) {
        self.identity = identity
        self.level = level
        self.startEpochSeconds = startEpochSeconds
        self.endEpochSeconds = endEpochSeconds
        self.maximumEntries = max(0, maximumEntries)
    }

    public func matches(_ record: Record) -> Bool {
        matches(Subject(
            identity: record.identity,
            bucket: record.event.level.messageType,
            timestamp: record.timestamp,
        ))
    }

    public func matches(_ entry: LogEntry) -> Bool {
        matches(Subject(
            identity: entry.identity,
            bucket: entry.level?.messageType,
            timestamp: entry.epochSeconds,
        ))
    }

    private struct Subject {
        let identity: Identity
        let bucket: String?
        let timestamp: TimeInterval
    }

    private func matches(_ subject: Subject) -> Bool {
        if let identity {
            if !identity.subsystem.isEmpty, subject.identity.subsystem != identity.subsystem {
                return false
            }
            if !identity.category.isEmpty, subject.identity.category != identity.category {
                return false
            }
        }
        if let level, subject.bucket != level.messageType {
            return false
        }
        if let start = startEpochSeconds, subject.timestamp < start {
            return false
        }
        if let end = endEpochSeconds, subject.timestamp > end {
            return false
        }
        return true
    }
}

@MemberwiseInit
public struct LogEntry: Sendable {
    public let epochSeconds: Double
    public let identity: Identity
    public let level: Level?
    public let message: String
    public let process: String?
    public let pid: Int?
    public let event: String?
    public let fields: Fields?
    public let span: String?
    public let file: String?
    public let function: String?
    public let line: UInt32?
}

public enum Redactor {
    private static let sensitiveKeyParts = [
        "password", "passphrase", "secret", "credential", "token", "apikey", "authorization",
    ]
    private static let locationKeyParts = [
        "path", "file", "url", "directory", "folder", "destination", "launchurl",
    ]

    public static func redact(_ event: Event) -> Event {
        Event(
            name: event.name,
            level: event.level,
            message: scrub(event.message),
            fields: redact(event.fields),
            location: event.location,
            span: event.span,
        )
    }

    public static func redact(_ fields: Fields) -> Fields {
        var safe: Fields = [:]
        safe.reserveCapacity(fields.count)
        for (key, value) in fields {
            let name = key.lowercased()
            guard !sensitiveKeyParts.contains(where: name.contains),
                  let value = value.publicValue
            else { continue }

            safe[key] = switch value {
            case let .text(text):
                .text(locationKeyParts.contains(where: name.contains)
                    ? maskedLocation(text)
                    : scrub(text))

            default:
                value
            }
        }
        return safe
    }

    public static func maskedLocation(_ value: String) -> String {
        let value = withoutCredential(value)
        if let separator = value.range(of: "://") {
            let hostStart = separator.upperBound
            let remainder = value[hostStart...]
            let hostEnd = remainder.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? value.endIndex
            return "\(value[..<hostEnd])/<redacted>"
        }
        if let slash = value.lastIndex(of: "/") {
            return String(value[value.index(after: slash)...])
        }
        return scrub(value)
    }

    private static func withoutCredential(_ token: String) -> String {
        guard let separator = token.range(of: "://") else { return token }

        let authority = token[separator.upperBound...]
        guard let at = authority.firstIndex(of: "@") else { return token }

        let boundary = authority.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" }
        let insideAuthority = boundary.map { at < $0 } ?? true
        guard insideAuthority else { return token }

        return String(token[..<separator.upperBound]) + String(authority[authority.index(after: at)...])
    }

    public static func scrub(_ text: String) -> String {
        var output = ""
        var cursor = text.startIndex
        while let found = text.range(of: "/Users/", range: cursor ..< text.endIndex) {
            output += text[cursor ..< found.lowerBound]
            let nameEnd = text[found.upperBound...].firstIndex(of: "/") ?? text.endIndex
            output += "/Users/<redacted>"
            cursor = nameEnd
        }
        output += text[cursor...]
        return output
            .split(separator: " ", omittingEmptySubsequences: false)
            .lazy
            .map { token -> String in
                let token = withoutCredential(String(token))
                if token.contains("://"), let cut = token.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                    return "\(token[..<cut])?<redacted>"
                }
                guard let slash = token.firstIndex(of: "/") else { return token }

                let lead = token[..<slash]
                guard lead.allSatisfy({ "\"'([{<".contains($0) }) else { return token }

                if token[slash...].hasPrefix("/Users/<redacted>") {
                    return token
                }
                return token[slash...].split(separator: "/").last.map { String(lead) + String($0) } ?? token
            }
            .joined(separator: " ")
    }
}
