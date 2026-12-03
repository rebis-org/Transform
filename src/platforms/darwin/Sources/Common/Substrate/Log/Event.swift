import Foundation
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

public struct Event: Sendable {
    public let name: String
    public let level: Level
    public let message: String
    public let fields: Fields
    public let location: Location
    public let span: SpanRef?

    public init(
        name: String,
        level: Level,
        message: String = "",
        fields: Fields = [:],
        location: Location = Location(),
        span: SpanRef? = nil,
    ) {
        self.name = name
        self.level = level
        self.message = message
        self.fields = fields
        self.location = location
        self.span = span
    }

    public var renderedMessage: String {
        if message.isEmpty { name } else { message }
    }
}
