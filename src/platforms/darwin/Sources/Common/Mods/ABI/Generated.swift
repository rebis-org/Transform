// GENERATED from src/common/pipeline/sources/mods/mods.pkl.
// Do not edit by hand.

public struct ModsStatus: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let ok = Self(rawValue: "ok")
    public static let invalidRequest = Self(rawValue: "invalidRequest")
    public static let unsupported = Self(rawValue: "unsupported")
    public static let denied = Self(rawValue: "denied")
    public static let invalidData = Self(rawValue: "invalidData")
    public static let resourceLimit = Self(rawValue: "resourceLimit")
    public static let unavailable = Self(rawValue: "unavailable")
    public static let internalFailure = Self(rawValue: "internalFailure")
    public static let cancelled = Self(rawValue: "cancelled")
    public static let conflict = Self(rawValue: "conflict")

    public static let all: [Self] = [
        .ok,
        .invalidRequest,
        .unsupported,
        .denied,
        .invalidData,
        .resourceLimit,
        .unavailable,
        .internalFailure,
        .cancelled,
        .conflict,
    ]
}

public enum ModsCapabilityID: UInt8, CaseIterable, Sendable, BitwiseCopyable {
    case rules = 1
    case listing = 2
    case archive = 3
    case log = 4
    case formats = 5
    case ui = 6
    case events = 7
    case config = 8
}

public enum ModsMethodID: UInt8, CaseIterable, Sendable, BitwiseCopyable {
    case rulesList = 1
    case listingProject = 2
    case archiveInfo = 3
    case archiveEntry = 4
    case archiveRead = 5
    case logWrite = 6
    case formatsMatch = 7
    case formatsList = 8
    case formatsRead = 9
    case uiRender = 10
    case eventsSubscribe = 11
    case configRead = 12
    case uiEvent = 13
}

public enum ModsLimitID: UInt8, CaseIterable, Sendable, BitwiseCopyable {
    case heapBytes = 0
    case callCpuMilliseconds = 1
    case quotaCpuMilliseconds = 2
    case quotaWindowMilliseconds = 3
    case timerCount = 4
    case linearMemoryBytes = 5
    case processMemoryBytes = 6
    case callWallMilliseconds = 7
    case moduleBytes = 8
    case manifestBytes = 9
    case sourceBytes = 10
    case listingEntries = 11
    case readBytes = 12
    case readBudgetBytes = 13
    case readCalls = 14
    case labelBytes = 15
    case activeMods = 16
    case failuresBeforeDisable = 17
    case uiNodes = 18
}

public enum ModsFrameKind: UInt8, Codable, CaseIterable, Sendable, BitwiseCopyable {
    case request = 0
    case response = 1
    case hostcallRequest = 2
    case hostcallResponse = 3
    case transferBegin = 4
    case transferChunk = 5
    case transferEnd = 6
    case cancel = 7
}

public enum ModsCapabilityDirection: String, Hashable, Sendable {
    case modToHost = "mod-to-host"
    case hostToMod = "host-to-mod"
}

public struct ModsMethodDescriptor: Sendable, Hashable {
    public let id: ModsMethodID
    public let name: String
    public let capability: ModsCapabilityID
}

public struct ModsCapabilityDescriptor: Sendable, Hashable {
    public let id: ModsCapabilityID
    public let name: String
    public let direction: ModsCapabilityDirection
    public let version: Int
    public let isReserved: Bool
}

public struct ModsLimitDescriptor: Sendable, Hashable {
    public let id: ModsLimitID
    public let key: String
    public let unit: String
    public let initial: Int
    public let minimum: Int
    public let maximum: Int
}

public struct ModsCapabilityRef: Codable, Hashable, Sendable {
    public let capability: String
    public let version: Int

    public init(capability: String, version: Int) {
        self.capability = capability
        self.version = version
    }
}

public enum ModsABI {
    public static let version = 1
    public static let manifestSchema = 1

    public static let capabilities: [ModsCapabilityDescriptor] = [
        .init(id: .rules, name: "rules", direction: .modToHost, version: 1, isReserved: false),
        .init(id: .listing, name: "listing", direction: .modToHost, version: 1, isReserved: false),
        .init(id: .archive, name: "archive", direction: .hostToMod, version: 1, isReserved: false),
        .init(id: .log, name: "log", direction: .hostToMod, version: 1, isReserved: false),
        .init(id: .formats, name: "formats", direction: .modToHost, version: 1, isReserved: true),
        .init(id: .ui, name: "ui", direction: .modToHost, version: 1, isReserved: false),
        .init(id: .events, name: "events", direction: .hostToMod, version: 1, isReserved: true),
        .init(id: .config, name: "config", direction: .hostToMod, version: 1, isReserved: true),
    ]

    public static let methods: [ModsMethodDescriptor] = [
        .init(id: .rulesList, name: "list", capability: .rules),
        .init(id: .listingProject, name: "project", capability: .listing),
        .init(id: .archiveInfo, name: "info", capability: .archive),
        .init(id: .archiveEntry, name: "entry", capability: .archive),
        .init(id: .archiveRead, name: "read", capability: .archive),
        .init(id: .logWrite, name: "write", capability: .log),
        .init(id: .formatsMatch, name: "match", capability: .formats),
        .init(id: .formatsList, name: "list", capability: .formats),
        .init(id: .formatsRead, name: "read", capability: .formats),
        .init(id: .uiRender, name: "render", capability: .ui),
        .init(id: .eventsSubscribe, name: "subscribe", capability: .events),
        .init(id: .configRead, name: "read", capability: .config),
        .init(id: .uiEvent, name: "event", capability: .ui),
    ]

    public static let limits: [ModsLimitDescriptor] = [
        .init(id: .heapBytes, key: "heapBytes", unit: "bytes", initial: 8_388_608, minimum: 1_048_576, maximum: 67_108_864),
        .init(id: .callCpuMilliseconds, key: "callCpuMilliseconds", unit: "milliseconds", initial: 500, minimum: 50, maximum: 5_000),
        .init(id: .quotaCpuMilliseconds, key: "quotaCpuMilliseconds", unit: "milliseconds", initial: 300, minimum: 0, maximum: 5_000),
        .init(id: .quotaWindowMilliseconds, key: "quotaWindowMilliseconds", unit: "milliseconds", initial: 1_000, minimum: 100, maximum: 60_000),
        .init(id: .timerCount, key: "timerCount", unit: "timers", initial: 64, minimum: 0, maximum: 1_024),
        .init(id: .linearMemoryBytes, key: "linearMemoryBytes", unit: "bytes", initial: 67_108_864, minimum: 8_388_608, maximum: 268_435_456),
        .init(id: .processMemoryBytes, key: "processMemoryBytes", unit: "bytes", initial: 268_435_456, minimum: 67_108_864, maximum: 1_073_741_824),
        .init(id: .callWallMilliseconds, key: "callWallMilliseconds", unit: "milliseconds", initial: 750, minimum: 50, maximum: 5_000),
        .init(id: .moduleBytes, key: "moduleBytes", unit: "bytes", initial: 67_108_864, minimum: 1_048_576, maximum: 134_217_728),
        .init(id: .manifestBytes, key: "manifestBytes", unit: "bytes", initial: 65_536, minimum: 1, maximum: 1_048_576),
        .init(id: .sourceBytes, key: "sourceBytes", unit: "bytes", initial: 262_144, minimum: 1, maximum: 4_194_304),
        .init(id: .listingEntries, key: "listingEntries", unit: "entries", initial: 4_096, minimum: 1, maximum: 7_680),
        .init(id: .readBytes, key: "readBytes", unit: "bytes", initial: 1_048_576, minimum: 4_096, maximum: 16_777_216),
        .init(id: .readBudgetBytes, key: "readBudgetBytes", unit: "bytes", initial: 8_388_608, minimum: 0, maximum: 268_435_456),
        .init(id: .readCalls, key: "readCalls", unit: "calls", initial: 256, minimum: 0, maximum: 4_096),
        .init(id: .labelBytes, key: "labelBytes", unit: "bytes", initial: 128, minimum: 16, maximum: 512),
        .init(id: .activeMods, key: "activeMods", unit: "mods", initial: 8, minimum: 1, maximum: 32),
        .init(id: .failuresBeforeDisable, key: "failuresBeforeDisable", unit: "failures", initial: 3, minimum: 1, maximum: 16),
        .init(id: .uiNodes, key: "uiNodes", unit: "nodes", initial: 128, minimum: 1, maximum: 4_096),
    ]
}

public enum ModsWire {
    public static let headerBytes = 5
    public static let maxPayloadBytes = 33_554_432
    public static let chunkBytes = 33_554_432
    public static let answerOverheadBytes = 256
}
