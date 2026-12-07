import Macros

@MemberwiseInit
public struct Rule: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case regex = "regex"
        case glob = "glob"
    }

    public var name: String
    public var pattern: String
    public var kind: Kind = .regex
    public var negation: Bool = false
    public var enabled: Bool = true

    private enum CodingKeys: String, CodingKey {
        case name = "name"
        case pattern = "pattern"
        case kind = "kind"
        case negation = "negation"
        case enabled = "enabled"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        pattern = try container.decode(String.self, forKey: .pattern)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .regex
        negation = try container.decodeIfPresent(Bool.self, forKey: .negation) ?? false
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public struct Entry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case file = "file"
        case directory = "directory"
        case symlink = "symlink"
        case hardlink = "hardlink"
    }

    public var ordinal: Int
    public var path: String
    public var name: String
    public var kind: Kind
    public var isDirectory: Bool
    public var size: UInt64?
    public var compressedSize: UInt64?
    public var compressionMethod: String?
    public var linkName: String?
    public var modificationTime: UInt64?
    public var isEncrypted: Bool

    public init(
        ordinal: Int,
        path: String,
        name: String? = nil,
        kind: Kind = .file,
        isDirectory: Bool? = nil,
        size: UInt64? = nil,
        compressedSize: UInt64? = nil,
        compressionMethod: String? = nil,
        linkName: String? = nil,
        modificationTime: UInt64? = nil,
        isEncrypted: Bool = false,
    ) {
        self.ordinal = ordinal
        self.path = path
        self.name = name ?? (path.split(separator: "/").last.map(String.init) ?? path)
        self.kind = kind
        self.isDirectory = isDirectory ?? (kind == .directory)
        self.size = size
        self.compressedSize = compressedSize
        self.compressionMethod = compressionMethod
        self.linkName = linkName
        self.modificationTime = modificationTime
        self.isEncrypted = isEncrypted
    }
}

@MemberwiseInit
public struct Decision: Codable, Sendable, Equatable {
    public var ordinal: Int
    public var hidden: Bool = false
    public var label: String?
    public var symbol: String?
    public var rank: Int?
    public var badge: String?
    public var accent: String?
}

@MemberwiseInit
public struct Listing: Codable, Sendable, Equatable {
    public var format: String
    public var entries: [Entry]
}

@MemberwiseInit
public struct ArchiveInfo: Codable, Sendable, Equatable {
    public var format: String
    public var entryCount: Int
}

@MemberwiseInit
public struct Node: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case text = "text"
        case icon = "icon"
        case row = "row"
        case section = "section"
        case button = "button"
        case toggle = "toggle"
        case spacer = "spacer"
    }

    public var kind: Kind
    public var text: String?
    public var symbol: String?
    public var action: String?
    public var isOn: Bool?
    public var children: [Self]?
}
