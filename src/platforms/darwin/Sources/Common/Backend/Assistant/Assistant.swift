import Foundation
import Macros

#if canImport(FoundationModels)
    import FoundationModels
#endif

@MemberwiseInit
public struct AssistantTurn: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var content: String
}

@MemberwiseInit
public struct AssistantContext: Equatable, Sendable {
    public var systemPrompt: String
    public var history: [AssistantTurn]
}

public enum AssistantAvailability: Equatable, Sendable {
    case available(source: AssistantSource)

    case unavailable(reason: AssistantUnavailableReason)
}

public enum AssistantUnavailableReason: Equatable, Sendable {
    case disabled
    case invalidEndpoint
    case insecureRemoteEndpoint
    case endpointIncludesRoute
    case appleIntelligenceDisabled
    case modelNotReady
    case deviceNotEligible
    case systemUnavailable
    case requiresAppleIntelligence
}

public enum AssistantFailure: Error, Equatable, Sendable {
    case unavailable
    case endpoint(AssistantEndpoint.Problem)
    case unreachable
    case requiresAuthentication
    case endpointStatus(Int)
    case malformedReply
    case noModels
    case credentialUnavailable

    public init(_ error: any Error) {
        switch error {
        case let failure as Self:
            self = failure

        case let problem as AssistantEndpoint.Problem:
            self = .endpoint(problem)

        default:
            self = .unreachable
        }
    }
}

extension AssistantEndpoint.Problem {
    public var reason: AssistantUnavailableReason {
        switch self {
        case .malformed:
            .invalidEndpoint

        case .insecureRemote:
            .insecureRemoteEndpoint

        case .includesRoute:
            .endpointIncludesRoute
        }
    }
}

@Client
public struct AssistantClient: Sendable {
    public var availability: @Sendable () async -> AssistantAvailability
    public var respond: @Sendable (AssistantContext) async throws -> AsyncThrowingStream<String, any Error>
    public var extractFilter: @Sendable (_ query: String, _ localeIdentifier: String) async throws -> ArchiveFilterSpec
}

private enum Resolution {
    case selection(Selection)

    case unavailable(AssistantUnavailableReason, AssistantFailure)
}

private enum Selection {
    case system
    case custom(endpoint: AssistantEndpoint)

    var source: AssistantSource {
        switch self {
        case .system:
            .system

        case .custom:
            .custom
        }
    }

    static func resolve(_ preferences: AssistantPreferences) -> Resolution {
        guard preferences.enabled else {
            return .unavailable(.disabled, .unavailable)
        }

        if preferences.source == .custom {
            switch AssistantEndpoint.resolve(preferences.endpointURL) {
            case let .success(endpoint):
                return .selection(.custom(endpoint: endpoint))

            case let .failure(problem):
                return .unavailable(problem.reason, .endpoint(problem))
            }
        }
        #if canImport(FoundationModels)
            if #available(anyAppleOS 26.0, *) {
                switch SystemLanguageModel.default.availability {
                case .available:
                    return .selection(.system)

                case let .unavailable(systemReason):
                    let reason: AssistantUnavailableReason = switch systemReason {
                    case .appleIntelligenceNotEnabled:
                        .appleIntelligenceDisabled

                    case .modelNotReady:
                        .modelNotReady

                    case .deviceNotEligible:
                        .deviceNotEligible

                    default:
                        .systemUnavailable
                    }
                    return .unavailable(reason, .unavailable)
                }
            }
        #endif
        return .unavailable(.requiresAppleIntelligence, .unavailable)
    }
}

extension AssistantClient {
    public static let liveValue = Self(
        availability: {
            switch Selection.resolve(AssistantPreferences.shared) {
            case let .selection(selection):
                .available(source: selection.source)

            case let .unavailable(reason, _):
                .unavailable(reason: reason)
            }
        },
        respond: { context in
            try Self.respond(context)
        },
        extractFilter: { query, localeIdentifier in
            try await Logs.withSpan("assistant.extractFilter", category: .app) { _ in
                try await Self.extract(query, localeIdentifier: localeIdentifier)
            }
        },
    )

    private static func respond(_ context: AssistantContext) throws -> AsyncThrowingStream<String, any Error> {
        switch Selection.resolve(AssistantPreferences.shared) {
        case let .selection(.custom(endpoint)):
            return customRespond(
                context,
                endpoint: endpoint,
                token: AssistantCredential.token(for: endpoint),
            )

        case .selection(.system):
            #if canImport(FoundationModels)
                if #available(anyAppleOS 26.0, *) {
                    return systemRespond(context)
                }
            #endif
            throw AssistantFailure.unavailable

        case let .unavailable(_, failure):
            throw failure
        }
    }

    private static func extract(_ query: String, localeIdentifier: String) async throws -> ArchiveFilterSpec {
        switch Selection.resolve(AssistantPreferences.shared) {
        case let .selection(.custom(endpoint)):
            let token = AssistantCredential.token(for: endpoint)
            let context = AssistantContext(
                systemPrompt: ArchiveFilterSpec.extractionPrompt(localeIdentifier: localeIdentifier),
                history: [AssistantTurn(role: .user, content: query)],
            )
            var text = ""
            for try await part in customRespond(context, endpoint: endpoint, token: token) {
                text += part
            }
            return try decodeFilter(text)

        case .selection(.system):
            #if canImport(FoundationModels)
                if #available(anyAppleOS 26.0, *) {
                    return try await guidedExtract(query)
                }
            #endif

            throw AssistantFailure.unavailable

        case let .unavailable(_, failure):
            throw failure
        }
    }
}

#if canImport(FoundationModels)

    @available(anyAppleOS 26.0, *)
    @Generable
    private struct GuidedArchiveFilter {
        @Guide(description: "Substring the entry name must contain.")
        var nameContains: String?

        @Guide(description: "File extensions to keep, without dots.")
        var pathExtensions: [String]?

        @Guide(description: "Minimum entry size in bytes.")
        var minBytes: Int?

        @Guide(description: "Maximum entry size in bytes.")
        var maxBytes: Int?

        @Guide(description: "Only entries modified within this many days.")
        var modifiedWithinDays: Int?

        @Guide(description: "Whether directories may be included.")
        var includeDirectories: Bool?

        @Guide(description: "Whether regular files may be included.")
        var includeFiles: Bool?
    }
#endif

extension AssistantClient {
    #if canImport(FoundationModels)
        @available(anyAppleOS 26.0, *)
        private static func systemRespond(_ context: AssistantContext) -> AsyncThrowingStream<String, any Error> {
            stream { continuation in
                try await Logs.withSpan("assistant.respond", category: .app) { _ in
                    let session = LanguageModelSession(
                        model: SystemLanguageModel.default,
                        instructions: context.systemPrompt,
                    )
                    for try await snapshot in session.streamResponse(to: combinedPrompt(for: context)) {
                        continuation.yield(snapshot.content)
                    }
                }
            }
        }

        @available(anyAppleOS 26.0, *)
        private static func guidedExtract(_ query: String) async throws -> ArchiveFilterSpec {
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                Extract archive entry filter criteria from the user's request. Fill only the fields the request actually constrains; leave the rest unset. \(ByteUnit.guide) A request that constrains nothing yields an empty result.
                """,
            )
            let guided = try await session.respond(to: query, generating: GuidedArchiveFilter.self).content
            return ArchiveFilterSpec(
                nameContains: guided.nameContains,
                pathExtensions: guided.pathExtensions?.isEmpty == true ? nil : guided.pathExtensions,
                minBytes: guided.minBytes.map(Int64.init),
                maxBytes: guided.maxBytes.map(Int64.init),
                modifiedWithinDays: guided.modifiedWithinDays,
                includeDirectories: guided.includeDirectories,
                includeFiles: guided.includeFiles,
            )
        }
    #endif

    private static func combinedPrompt(for context: AssistantContext) -> String {
        var parts: [String] = []
        for turn in context.history {
            switch turn.role {
            case .user:
                parts.append("User: \(turn.content)")

            case .assistant:
                parts.append("Assistant: \(turn.content)")
            }
        }
        return parts.joined(separator: "\n")
    }
}

private struct ChatPayload: Encodable {
    struct Message: Encodable {
        var role: String
        var content: String
    }

    var model: String
    var messages: [Message]
    var temperature: Double
    var maxTokens: Int?

    enum CodingKeys: String, CodingKey {
        case model = "model"
        case messages = "messages"
        case temperature = "temperature"
        case maxTokens = "max_tokens"
    }
}

private struct ChatReplyMessage: Decodable {
    var content: String
}

private struct ChatReply: Decodable {
    struct Choice: Decodable {
        var message: ChatReplyMessage
    }

    var choices: [Choice]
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
    private static let directSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static let chatTimeout: TimeInterval = 180
    private static let probeTimeout: TimeInterval = 30

    private static func authorized(_ url: URL, token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func confirm(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AssistantFailure.unreachable
        }
        guard (200 ... 299).contains(http.statusCode) else {
            let failure: AssistantFailure = switch http.statusCode {
            case 401, 403:
                .requiresAuthentication

            default:
                .endpointStatus(http.statusCode)
            }
            throw failure
        }
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await directSession.data(for: request)
        try confirm(response)
        return data
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw AssistantFailure.malformedReply
        }

        return value
    }

    private static func chatRequest(
        _ payload: ChatPayload,
        to url: URL,
        token: String?,
        timeout: TimeInterval,
    ) throws -> URLRequest {
        var request = authorized(url, token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    private static func customRespond(
        _ context: AssistantContext,
        endpoint: AssistantEndpoint,
        token: String?,
    ) -> AsyncThrowingStream<String, any Error> {
        stream { continuation in
            try await Logs.withSpan("assistant.respond", category: .app) { _ in
                let payload = ChatPayload(
                    model: AssistantPreferences.shared.model,
                    messages: [ChatPayload.Message(role: "system", content: context.systemPrompt)]
                        + context.history.map { turn in
                            ChatPayload.Message(
                                role: turn.role == .user ? "user" : "assistant",
                                content: turn.content,
                            )
                        },
                    temperature: 0.4,
                )
                let request = try chatRequest(
                    payload,
                    to: endpoint.url(.chatCompletions),
                    token: token,
                    timeout: chatTimeout,
                )
                let data = try await send(request)
                let reply = try decode(ChatReply.self, from: data)
                guard let content = reply.choices.first?.message.content else {
                    throw AssistantFailure.malformedReply
                }

                continuation.yield(trimmingResponseTerminators(content))
            }
        }
    }

    private static func stream(
        _ work: @escaping @Sendable (AsyncThrowingStream<String, any Error>.Continuation) async throws -> Void,
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = OwnedTask.run(priority: .userInitiated) {
                do {
                    try await work(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension AssistantClient {
    static let responseTerminators = [
        "<|im_end|>",
        "<|im_start|>",
        "<|eot_id|>",
        "<|endoftext|>",
        "</s>",
    ]

    static func trimmingResponseTerminators(_ text: String) -> String {
        var trimmed = text
        while true {
            let stripped = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let terminator = responseTerminators.first(where: { stripped.hasSuffix($0) }) else {
                return stripped
            }

            trimmed = String(stripped.dropLast(terminator.count))
        }
    }
}

extension AssistantClient {
    public static func fetchModels(
        endpoint: AssistantEndpoint,
        token: String?,
    ) async throws -> [String] {
        try await Logs.withSpan("assistant.models", category: .app) { _ in
            var request = Self.authorized(endpoint.url(.models), token: token)
            request.timeoutInterval = probeTimeout

            let data = try await Self.send(request)
            let list = try Self.decode(ModelList.self, from: data)
            return list.data.map(\.id).sorted()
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

            let payload = ChatPayload(
                model: model,
                messages: [
                    ChatPayload.Message(role: "system", content: "Reply with the single word OK."),
                    ChatPayload.Message(role: "user", content: "Ping."),
                ],
                temperature: 0,
                maxTokens: 8,
            )
            let request = try chatRequest(
                payload,
                to: endpoint.url(.chatCompletions),
                token: token,
                timeout: probeTimeout,
            )
            _ = try await send(request)

            return models
        }
    }
}

private struct ModelList: Decodable {
    struct Entry: Decodable {
        var id: String
    }

    var data: [Entry]
}
