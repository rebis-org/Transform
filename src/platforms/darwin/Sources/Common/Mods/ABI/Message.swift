import Macros

public enum ModsOutcome<Value> {
    case value(Value)
    case status(ModsStatus, String)
}

public enum ModsFrontend: String, CaseIterable, Sendable, Equatable {
    case javaScript = "js"
    case wasm = "wasm"

    public var entryExtension: String { rawValue }
}

extension ModsFrontend {
    public var entryLimit: ModsLimitID {
        switch self {
        case .javaScript:
            .sourceBytes

        case .wasm:
            .moduleBytes
        }
    }
}

public enum ModsControl: String, CaseIterable, Sendable {
    case ping = "ping"
    case shutdown = "shutdown"
    case hello = "hello"
    case load = "load"

    public static let capability = "control"
}

@MemberwiseInit
public struct ModsRequest: ModsWireValue, Equatable {
    public var abi: Int = ModsABI.version
    public var capability: String
    public var version: Int = 1
    public var method: String
    public var id: Int
    public var payload: ModsJSON?

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema {
            Self(abi: ModsABI.version, capability: "", version: 1, method: "", id: 0, payload: nil)
        }
        schema.field("abi", get: { $0.abi }, set: { root, value in root.abi = value })
        schema.field("capability", get: { $0.capability }, set: { root, value in root.capability = value })
        schema.field("version", get: { $0.version }, set: { root, value in root.version = value })
        schema.field("method", get: { $0.method }, set: { root, value in root.method = value })
        schema.field("id", get: { $0.id }, set: { root, value in root.id = value })
        schema.optional("payload", get: { $0.payload }, set: { root, value in root.payload = value })
        return schema
    }()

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
public struct ModsCancel: ModsWireValue, Equatable {
    public var id: Int

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(id: 0) }
        schema.field("id", get: { $0.id }, set: { root, value in root.id = value })
        return schema
    }()
}

@MemberwiseInit
public struct ModsOrigin: ModsWireValue, Equatable {
    public static let sourceByteLimit = 128

    public var source: String
    public var line: Int
    public var column: Int

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(source: "", line: 0, column: 0) }
        schema.field("source", get: { $0.source }, set: { root, value in root.source = value })
        schema.field("line", get: { $0.line }, set: { root, value in root.line = value })
        schema.field("column", get: { $0.column }, set: { root, value in root.column = value })
        return schema
    }()

    public static func validate(_ value: inout Self) -> Bool {
        !value.source.isEmpty
            && value.source.utf8.count <= sourceByteLimit
            && value.line > 0
            && value.column > 0
    }
}

@MemberwiseInit
public struct ModsResponse: ModsWireValue, Equatable {
    public var id: Int
    public var status: ModsStatus
    public var value: ModsJSON?
    public var diagnostic: String?
    public var origin: ModsOrigin?

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema {
            Self(id: 0, status: .ok, value: nil, diagnostic: nil, origin: nil)
        }
        schema.field("id", get: { $0.id }, set: { root, value in root.id = value })
        schema.field("status", get: { $0.status }, set: { root, value in root.status = value })
        schema.optional("value", get: { $0.value }, set: { root, value in root.value = value })
        schema.optional("message", get: { $0.diagnostic }, set: { root, value in root.diagnostic = value }, lenient: true)
        schema.optional("origin", get: { $0.origin }, set: { root, value in root.origin = value }, lenient: true)
        return schema
    }()
}

@MemberwiseInit
public struct ModsHello: ModsWireValue, Equatable {
    public var abi: Int
    public var hostVersion: String
    public var capabilities: [ModsCapabilityRef]

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(abi: 0, hostVersion: "", capabilities: []) }
        schema.field("abi", get: { $0.abi }, set: { root, value in root.abi = value })
        schema.field("hostVersion", get: { $0.hostVersion }, set: { root, value in root.hostVersion = value })
        schema.array("capabilities", get: { $0.capabilities }, set: { root, value in root.capabilities = value })
        return schema
    }()
}

@MemberwiseInit
public struct ModsCapabilitySummary: ModsWireValue, Equatable {
    public var capability: String
    public var version: Int
    public var state: String

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(capability: "", version: 0, state: "") }
        schema.field("capability", get: { $0.capability }, set: { root, value in root.capability = value })
        schema.field("version", get: { $0.version }, set: { root, value in root.version = value })
        schema.field("state", get: { $0.state }, set: { root, value in root.state = value })
        return schema
    }()
}

@MemberwiseInit
public struct ModsReady: ModsWireValue, Equatable {
    public var abi: Int
    public var capabilities: [ModsCapabilitySummary]
    public var diagnostics: [String]

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(abi: 0, capabilities: [], diagnostics: []) }
        schema.field("abi", get: { $0.abi }, set: { root, value in root.abi = value })
        schema.array("capabilities", get: { $0.capabilities }, set: { root, value in root.capabilities = value })
        schema.array("diagnostics", get: { $0.diagnostics }, set: { root, value in root.diagnostics = value })
        return schema
    }()
}

@MemberwiseInit
public struct ModsLoadRequest: ModsWireValue, Equatable {
    public var frontend: ModsFrontend
    public var totalBytes: Int
    public var digest: UInt64

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(frontend: .javaScript, totalBytes: 0, digest: 0) }
        schema.field("frontend", get: { $0.frontend }, set: { root, value in root.frontend = value })
        schema.field("totalBytes", get: { $0.totalBytes }, set: { root, value in root.totalBytes = value })
        schema.field("digest", get: { $0.digest }, set: { root, value in root.digest = value })
        return schema
    }()
}

extension ModsCapabilityRef: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Self? {
        guard let capability = tree.text("capability"),
              let version = tree.int("version") else { return nil }

        return Self(capability: capability, version: version)
    }

    public var tree: ModsJSON {
        .object(["capability": .string(capability), "version": .integer(Int64(version))])
    }
}

@MemberwiseInit
public struct ModsABIRange: ModsWireValue, Equatable {
    public var minimum: Int
    public var maximum: Int

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema { Self(minimum: 0, maximum: 0) }
        schema.field("min", get: { $0.minimum }, set: { root, value in root.minimum = value })
        schema.field("max", get: { $0.maximum }, set: { root, value in root.maximum = value })
        return schema
    }()
}

@MemberwiseInit
public struct ModsManifest: ModsWireValue, Equatable {
    public var abi: ModsABIRange
    public var schema: Int = ModsABI.manifestSchema
    public var id: String
    public var name: String
    public var version: String
    public var frontend: ModsFrontend
    public var entry: String
    public var capabilities: [ModsCapabilityRef] = []
    public var limits: [String: Int] = [:]

    public static let schema: ModsSchema<Self> = {
        var schema = ModsSchema {
            Self(
                abi: ModsABIRange(minimum: 0, maximum: 0),
                schema: ModsABI.manifestSchema,
                id: "",
                name: "",
                version: "",
                frontend: .javaScript,
                entry: "",
                capabilities: [],
                limits: [:],
            )
        }
        schema.field("abi", get: { $0.abi }, set: { root, value in root.abi = value })
        schema.field("schema", get: { $0.schema }, set: { root, value in root.schema = value })
        schema.field("id", get: { $0.id }, set: { root, value in root.id = value })
        schema.field("name", get: { $0.name }, set: { root, value in root.name = value })
        schema.field("version", get: { $0.version }, set: { root, value in root.version = value })
        schema.field("frontend", get: { $0.frontend }, set: { root, value in root.frontend = value })
        schema.field("entry", get: { $0.entry }, set: { root, value in root.entry = value })
        schema.array("capabilities", get: { $0.capabilities }, set: { root, value in root.capabilities = value })
        schema.dictionary("limits", get: { $0.limits }, set: { root, value in root.limits = value })
        return schema
    }()

    public static func validate(_ value: inout Self) -> Bool {
        value.schema == ModsABI.manifestSchema && value.abi.minimum <= value.abi.maximum
    }

    public func tree(limits: [String: Int]) -> ModsJSON {
        var copy = self
        copy.limits = limits
        return copy.tree
    }
}
