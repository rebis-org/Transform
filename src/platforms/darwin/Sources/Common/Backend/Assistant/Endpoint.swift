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

    private static let defaultPorts = ["http": 80, "https": 443]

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
        if components.port == Self.defaultPorts[scheme] {
            components.port = nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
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
        let text = if host.hasPrefix("["), host.hasSuffix("]") {
            String(host.dropFirst().dropLast())
        } else {
            host
        }
        var ipv4 = in_addr()
        if unsafe inet_pton(AF_INET, text, &ipv4) == 1 {
            return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
        }
        var ipv6 = in6_addr()
        if unsafe inet_pton(AF_INET6, text, &ipv6) == 1 {
            return withUnsafeBytes(of: &ipv6) { raw in
                let octets: [UInt8] = unsafe Array(raw)
                let loopback = octets[0 ..< 15].allSatisfy { $0 == 0 } && octets[15] == 1
                let mapped = octets[0 ..< 10].allSatisfy { $0 == 0 }
                    && octets[10] == 0xFF && octets[11] == 0xFF

                return loopback || (mapped && octets[12] == 127)
            }
        }
        return text.lowercased() == "localhost"
    }
}

public enum AssistantCredential {
    #if canImport(Security)
        private static let service = "dev.rebis.transform.assistant"

        public static func token(for endpoint: AssistantEndpoint) -> String? {
            var query = baseQuery(endpoint.origin)
            query[kSecReturnData as CFString] = true
            query[kSecMatchLimit as CFString] = kSecMatchLimitOne

            var item: CFTypeRef?
            let status = unsafe SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, let data = item as? Data else {
                if status != errSecItemNotFound {
                    log("assistant.credential.readFailed", status)
                }
                return nil
            }

            return String(data: data, encoding: .utf8)
        }

        @discardableResult
        public static func store(_ token: String, for endpoint: AssistantEndpoint) -> Bool {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                remove(for: endpoint)
                return true
            }

            let query = baseQuery(endpoint.origin)
            let data = Data(trimmed.utf8)

            let updateStatus = SecItemUpdate(
                query as CFDictionary,
                [
                    kSecValueData as CFString: data,
                    kSecAttrAccessible as CFString: Self.accessible,
                ] as CFDictionary,
            )
            let status: OSStatus
            if updateStatus == errSecItemNotFound {
                var item = query
                item[kSecValueData as CFString] = data
                item[kSecAttrAccessible as CFString] = Self.accessible
                status = SecItemAdd(item as CFDictionary, nil)
            } else {
                status = updateStatus
            }
            if status != errSecSuccess {
                log("assistant.credential.storeFailed", status)
            }
            return status == errSecSuccess
        }

        public static func remove(for endpoint: AssistantEndpoint) {
            SecItemDelete(baseQuery(endpoint.origin) as CFDictionary)
        }

        private static var accessible: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

        private static func baseQuery(_ origin: String) -> [CFString: Any] {
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: origin,
                kSecUseDataProtectionKeychain: true,
                kSecAttrSynchronizable: false,
            ]
        }

        private static func log(_ event: String, _ status: OSStatus) {
            Logs.emit(
                event,
                category: .app,
                level: .warning,
                fields: ["status": .integer(Int64(status))],
            )
        }
    #else
        public static func token(for _: AssistantEndpoint) -> String? { nil }

        @discardableResult
        public static func store(_: String, for _: AssistantEndpoint) -> Bool { true }

        public static func remove(for _: AssistantEndpoint) {}
    #endif
}

struct CustomEndpoint: Sendable {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static let chatTimeout: TimeInterval = 180
    private static let probeTimeout: TimeInterval = 30

    let endpoint: AssistantEndpoint
    let token: String?

    init(_ endpoint: AssistantEndpoint) {
        self.init(endpoint, token: AssistantCredential.token(for: endpoint))
    }

    init(_ endpoint: AssistantEndpoint, token: String?) {
        self.endpoint = endpoint
        self.token = token
    }

    func models() async throws -> [String] {
        let request = request(.models, timeout: Self.probeTimeout)

        return try await Self.decode(ModelList.self, from: Self.transmit(request)).data.map(\.id).sorted()
    }

    func ping(model: String) async throws {
        let payload = ChatPayload(
            model: model,
            messages: [
                ChatPayload.Message(role: "system", content: "Reply with the single word OK."),
                ChatPayload.Message(role: "user", content: "Ping."),
            ],
            temperature: 0,
            maxTokens: 8,
        )
        _ = try await send(payload, timeout: Self.probeTimeout)
    }

    func reply(to context: AssistantContext) async throws -> String {
        let payload = ChatPayload(
            model: AssistantPreferences.shared.model,
            messages: ChatPayload.messages(for: context),
            temperature: 0.4,
        )
        let reply = try await Self.decode(ChatReply.self, from: send(payload, timeout: Self.chatTimeout))
        guard let content = reply.choices.first?.message.content else {
            throw AssistantFailure.malformedReply
        }

        return AssistantClient.trimmingResponseTerminators(content)
    }

    private func send(_ payload: ChatPayload, timeout: TimeInterval) async throws -> Data {
        var request = request(.chatCompletions, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        return try await Self.transmit(request)
    }

    private func request(_ route: AssistantEndpoint.Route, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: endpoint.url(route))
        request.timeoutInterval = timeout
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func transmit(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try confirm(response)
        return data
    }

    private static func confirm(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AssistantFailure.unreachable
        }
        guard (200 ... 299).contains(http.statusCode) else {
            switch http.statusCode {
            case 401, 403:
                throw AssistantFailure.requiresAuthentication

            default:
                throw AssistantFailure.endpointStatus(http.statusCode)
            }
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw AssistantFailure.malformedReply
        }

        return value
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: (URLRequest?) -> Void,
    ) {
        completionHandler(nil)
    }
}

extension AssistantClient {
    public static func fetchModels(
        endpoint: AssistantEndpoint,
        token: String?,
    ) async throws -> [String] {
        try await Logs.withSpan("assistant.models", category: .app) { _ in
            try await CustomEndpoint(endpoint, token: token).models()
        }
    }

    public static func probe(
        endpoint: AssistantEndpoint,
        token: String?,
    ) async throws -> [String] {
        try await Logs.withSpan("assistant.probe", category: .app) { _ in
            let models = try await fetchModels(endpoint: endpoint, token: token)
            guard let model = models.first else {
                throw AssistantFailure.noModels
            }

            try await CustomEndpoint(endpoint, token: token).ping(model: model)
            return models
        }
    }
}
