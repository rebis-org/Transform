public import Foundation
import Darwin
import Macros

@MemberwiseInit(access: "private")
public struct AssistantEndpoint: Equatable, Sendable {
    public enum Problem: Error, Equatable, Sendable {
        case malformed
        case insecureRemote

        case includesRoute
    }

    public enum Route: CaseIterable, Sendable {
        case chatCompletions
        case models

        fileprivate var path: String {
            switch self {
            case .chatCompletions:
                "chat/completions"

            case .models:
                "models"
            }
        }
    }

    public let base: URL

    public static func resolve(_ text: String) -> Result<Self, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return .failure(.malformed) }

        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        if components.port == Self.defaultPort(for: scheme) {
            components.port = nil
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if Route.allCases.contains(where: { path.hasSuffix("/" + $0.path) }) {
            return .failure(.includesRoute)
        }
        components.path = path
        guard let base = components.url else { return .failure(.malformed) }

        if scheme == "http", !isLoopbackHost(host) {
            return .failure(.insecureRemote)
        }
        return .success(Self(base: base))
    }

    private static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "http":
            80

        case "https":
            443

        default:
            nil
        }
    }

    public func url(_ route: Route) -> URL {
        base.appending(path: route.path)
    }

    public var origin: String {
        let scheme = base.scheme ?? ""
        let host = base.host() ?? ""
        guard let port = base.port else { return "\(scheme)://\(host)" }

        return "\(scheme)://\(host):\(port)"
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        var ipv4 = in_addr()
        if unsafe inet_pton(AF_INET, host, &ipv4) == 1 {
            return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
        }
        var ipv6 = in6_addr()
        if unsafe inet_pton(AF_INET6, host, &ipv6) == 1 {
            return withUnsafeBytes(of: &ipv6) { raw in
                let octets: [UInt8] = unsafe raw.withMemoryRebound(to: UInt8.self) { unsafe Array($0) }

                let loopback = octets[0 ... 14].allSatisfy { $0 == 0 } && octets[15] == 1

                let mapped = octets[0 ... 9].allSatisfy { $0 == 0 }
                    && octets[10] == 0xFF && octets[11] == 0xFF
                return loopback || (mapped && octets[12] == 127)
            }
        }

        return host.lowercased() == "localhost"
    }
}
