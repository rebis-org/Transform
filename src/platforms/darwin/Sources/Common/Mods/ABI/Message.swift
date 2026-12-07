import Macros

public protocol ModsWireValue: Codable, Sendable, Equatable {
    init?(_ tree: ModsJSON)

    var tree: ModsJSON { get }
}

extension ModsWireValue {
    public init?(_ tree: ModsJSON) {
        guard let value = ModsCodec.decode(Self.self, from: tree) else { return nil }

        self = value
    }

    public var tree: ModsJSON { ModsCodec.encode(self) ?? .null }
}

public enum ModsOutcome<Value> {
    case value(Value)
    case status(ModsStatus, String)
}

public enum ModsFrontend: String, Codable, CaseIterable, Sendable {
    case javaScript = "js"
    case wasm = "wasm"

    public var entryExtension: String { rawValue }
}

public enum ModsControl: String, CaseIterable, Sendable {
    case ping = "ping"
    case shutdown = "shutdown"
    case hello = "hello"
    case load = "load"

    public static let capability = "control"
}

@MemberwiseInit
public struct ModsRequest: ModsWireValue {
    public var abi: Int = ModsABI.version
    public let capability: String
    public var version: Int = 1
    public let method: String
    public let id: Int
    public var payload: ModsJSON?

    private enum CodingKeys: String, CodingKey {
        case abi = "abi"
        case capability = "capability"
        case version = "version"
        case method = "method"
        case id = "id"
        case payload = "payload"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        abi = try container.decode(Int.self, forKey: .abi)
        capability = try container.decode(String.self, forKey: .capability)
        version = try container.decode(Int.self, forKey: .version)
        method = try container.decode(String.self, forKey: .method)
        id = try container.decode(Int.self, forKey: .id)
        payload = container.contains(.payload) ? try container.decode(ModsJSON.self, forKey: .payload) : nil
    }

    public func answer(
        _ status: ModsStatus = .ok,
        value: ModsJSON? = nil,
        diagnostic: String? = nil,
        origin: ModsOrigin? = nil,
    ) -> ModsResponse {
        ModsResponse(id: id, status: status, value: value, diagnostic: diagnostic, origin: origin)
    }
}

@MemberwiseInit
public struct ModsCancel: ModsWireValue {
    public let id: Int
}

@MemberwiseInit
public struct ModsOrigin: ModsWireValue {
    public static let sourceByteLimit = 128

    public let source: String
    public let line: Int
    public let column: Int

    private enum CodingKeys: String, CodingKey {
        case source = "source"
        case line = "line"
        case column = "column"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let source = try container.decode(String.self, forKey: .source)
        let line = try container.decode(Int.self, forKey: .line)
        let column = try container.decode(Int.self, forKey: .column)
        guard !source.isEmpty,
              source.utf8.count <= Self.sourceByteLimit,
              line > 0, column > 0 else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "An origin is outside its bounds."),
            )
        }

        self.source = source
        self.line = line
        self.column = column
    }
}

@MemberwiseInit
public struct ModsResponse: ModsWireValue {
    public let id: Int
    public let status: ModsStatus
    public let value: ModsJSON?
    public let diagnostic: String?
    public var origin: ModsOrigin?

    private enum CodingKeys: String, CodingKey {
        case id = "id"
        case status = "status"
        case value = "value"
        case origin = "origin"
        case diagnostic = "message"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        status = try container.decode(ModsStatus.self, forKey: .status)
        value = container.contains(.value) ? try container.decode(ModsJSON.self, forKey: .value) : nil
        diagnostic = try container.decodeIfPresent(ModsJSON.self, forKey: .diagnostic)?.stringValue
        origin = try? container.decodeIfPresent(ModsOrigin.self, forKey: .origin)
    }
}

@MemberwiseInit
public struct ModsHello: ModsWireValue {
    public let abi: Int
    public let hostVersion: String
    public let capabilities: [ModsCapabilityRef]
}

@MemberwiseInit
public struct ModsCapabilitySummary: ModsWireValue {
    public let capability: String
    public let version: Int
    public let state: String
}

@MemberwiseInit
public struct ModsReady: ModsWireValue {
    public let abi: Int
    public let capabilities: [ModsCapabilitySummary]
    public let diagnostics: [String]
}

@MemberwiseInit
public struct ModsLoadRequest: ModsWireValue {
    public let frontend: ModsFrontend
    public let totalBytes: Int
    public let digest: UInt64
}

@MemberwiseInit
public struct ModsABIRange: Codable, Sendable, Equatable {
    public let minimum: Int
    public let maximum: Int

    private enum CodingKeys: String, CodingKey {
        case minimum = "min"
        case maximum = "max"
    }
}

@MemberwiseInit
public struct ModsManifest: ModsWireValue {
    public let abi: ModsABIRange
    public var schema: Int = ModsABI.manifestSchema
    public let id: String
    public let name: String
    public let version: String
    public let frontend: ModsFrontend
    public let entry: String
    public let capabilities: [ModsCapabilityRef]
    public let limits: [String: Int]

    private enum CodingKeys: String, CodingKey {
        case abi = "abi"
        case schema = "schema"
        case id = "id"
        case name = "name"
        case version = "version"
        case frontend = "frontend"
        case entry = "entry"
        case capabilities = "capabilities"
        case limits = "limits"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try container.decode(Int.self, forKey: .schema)
        guard schema == ModsABI.manifestSchema else {
            throw DecodingError.dataCorruptedError(
                forKey: .schema,
                in: container,
                debugDescription: "The manifest schema \(schema) is not supported.",
            )
        }

        let abi = try container.decode(ModsABIRange.self, forKey: .abi)
        guard abi.minimum <= abi.maximum else {
            throw DecodingError.dataCorruptedError(
                forKey: .abi,
                in: container,
                debugDescription: "The manifest's ABI range is empty.",
            )
        }

        self.schema = schema
        self.abi = abi
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(String.self, forKey: .version)
        frontend = try container.decode(ModsFrontend.self, forKey: .frontend)
        entry = try container.decode(String.self, forKey: .entry)
        capabilities = try container.decodeIfPresent([ModsCapabilityRef].self, forKey: .capabilities) ?? []
        let declared = try container.decodeIfPresent([String: ModsJSON].self, forKey: .limits) ?? [:]
        limits = declared.compactMapValues { $0.integerValue.map(Int.init) }
    }

    public func tree(limits: [String: Int]) -> ModsJSON {
        ModsCodec.encode(Self(
            abi: abi,
            schema: schema,
            id: id,
            name: name,
            version: version,
            frontend: frontend,
            entry: entry,
            capabilities: capabilities,
            limits: limits,
        )) ?? .null
    }
}
