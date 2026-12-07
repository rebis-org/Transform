public import Foundation
import Macros

public protocol HostTransport {
    func call(_ method: String, _ payload: Data) -> Data
}

@MemberwiseInit
public struct Host {
    public let transport: any HostTransport

    public func call(_ method: String, _ payload: Data = Data()) -> Data {
        transport.call(method, payload)
    }
}

public protocol Mod: Sendable {}

public protocol RulesProvider: Mod {
    static func rules() -> [Rule]
}

public protocol ListingProvider: Mod {
    static func project(_ listing: Listing) -> [Decision]
}

public protocol UIProvider: Mod {
    static func render() -> [Node]
    static func event(action: String, isOn: Bool) -> [Node]
}
