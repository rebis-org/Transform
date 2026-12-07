public import Foundation

@objc public protocol ModsServiceXPC {
    @objc func open(reply: @escaping (Bool, String) -> Void)

    @objc func send(_ kind: UInt8, _ payload: Data)

    @objc func close()
}

@objc public protocol ModsClientXPC: Sendable {
    @objc func receive(_ kind: UInt8, _ payload: Data)

    @objc func died(_ reason: String)
}

public enum ModsServiceIdentity {
    public static let suffix = ".mods.service"
    public static let fallbackBundleIdentifier = "dev.rebis.transform"

    public static func name(for bundleIdentifier: String) -> String {
        bundleIdentifier + suffix
    }

    public static func name(in bundle: Bundle = .main) -> String {
        name(for: bundle.bundleIdentifier ?? fallbackBundleIdentifier)
    }
}

public enum ModsXPCMessage: Codable, Sendable, Equatable {
    case open

    case opened(ok: Bool, reason: String)

    case frame(kind: ModsFrameKind, payload: Data)

    case died(reason: String)

    case close
}
