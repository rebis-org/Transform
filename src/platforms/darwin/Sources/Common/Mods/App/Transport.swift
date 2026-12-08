public import Foundation
public import ModsABI

public protocol ModsTransport: Sendable {
    func start() async throws(ModsSessionError)
    func setHostcallHandler(_ handler: @escaping ModsHostcallHandler) async
    func request(_ request: ModsRequest, deadline: Duration) async throws(ModsSessionError) -> ModsResponse
    func stream(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse
    func shutdown() async
}

public enum ModsTransportChoice: String, Sendable, CaseIterable {
    case service = "service"
    case helper = "helper"
}

extension ModsSession {
    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
    ) {
        let link = ModsProcessLink(executable: executable, arguments: arguments, environment: environment)
        self.init(link: link) { await link.settleTermination() }
    }

    public init(
        serviceName: String = ModsServiceIdentity.serviceIdentifier(),
        openTimeout: Duration = .seconds(15),
    ) {
        self.init(link: ModsConnectionLink(serviceName: serviceName, openTimeout: openTimeout))
    }

    @available(macOS 26.0, *)
    public init(openTimeout: Duration = .seconds(15)) {
        self.init(link: ModsXPCLink(openTimeout: openTimeout))
    }
}

public func modsTransportFactory(
    choice: @escaping @MainActor () -> ModsTransportChoice,
) -> @MainActor (URL) -> any ModsTransport {
    { helperURL in
        let preference = choice()
        let service: @Sendable () -> any ModsLink = { serviceLink() }
        let pipe: @Sendable () -> any ModsLink = { ModsProcessLink(executable: helperURL) }
        let primary = preference == .service ? service : pipe
        let secondary = preference == .service ? pipe : service
        return ModsSession(link: ModsFallbackLink(primary: primary, secondary: secondary))
    }
}

private func serviceLink() -> any ModsLink {
    if #available(macOS 26.0, *) {
        return ModsXPCLink(openTimeout: .seconds(5))
    }

    return ModsConnectionLink(openTimeout: .seconds(5))
}
