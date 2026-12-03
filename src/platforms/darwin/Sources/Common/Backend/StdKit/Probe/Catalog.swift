import Foundation
import Macros

@MemberwiseInit
public struct CatalogProfile: Codable, Equatable, Sendable {
    public var name: String

    public var commandMask: UInt32
    public var capabilityMask: UInt32
    public var sizing: String
    public var commit: String

    enum CodingKeys: String, CodingKey {
        case name = "name"
        case commandMask = "command_mask"
        case capabilityMask = "capability_mask"
        case sizing = "sizing"
        case commit = "commit"
    }
}

@MemberwiseInit
public struct CatalogSurface: Codable, Equatable, Sendable {
    public var profiles: [CatalogProfile]

    enum CodingKeys: String, CodingKey {
        case profiles = "descriptors"
    }
}

public enum Catalog: Sendable {
    public static func fetch() throws -> CatalogSurface {
        try Logs.withSpan("engine.catalog", category: .engine) { _ in
            try JSONDecoder().decode(CatalogSurface.self, from: Envelope.runCatalog())
        }
    }
}
