import Macros
import Substrate

#if canImport(FoundationModels)
    import FoundationModels
#endif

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

extension AssistantUnavailableReason {
    var failure: AssistantFailure {
        switch self {
        case .invalidEndpoint:
            .endpoint(.malformed)

        case .insecureRemoteEndpoint:
            .endpoint(.insecureRemote)

        case .endpointIncludesRoute:
            .endpoint(.includesRoute)

        case .appleIntelligenceDisabled, .deviceNotEligible, .disabled, .modelNotReady, .requiresAppleIntelligence,
             .systemUnavailable:
            .unavailable
        }
    }
}

@Client
public struct AssistantClient: Sendable {
    public var availability: @Sendable () async -> AssistantAvailability
    public var respond: @Sendable (AssistantContext) async throws -> AsyncThrowingStream<String, any Error>
    public var extractFilter: @Sendable (_ query: String, _ localeIdentifier: String) async throws -> ArchiveFilterSpec
}

private enum AssistantOperation: String, Sendable {
    case extractFilter = "extractFilter"
    case respond = "respond"

    var span: String { "assistant." + rawValue }
}

@MemberwiseInit(access: "internal")
private struct AssistantRun: Sendable {
    let operation: AssistantOperation
    let source: AssistantSource
    let model: String
    var trim: String?
    var strategy: String = "none"
    var keptTurns: Int?
    var droppedTurns: Int?
    var budgetTokens: Int?

    func emit(outcome: String) {
        var fields: Fields = [
            "operation": .text(operation.rawValue),
            "source": .text(source.rawValue),
            "model": .text(model),
            "strategy": .text(strategy),
            "outcome": .text(outcome),
        ]
        if let trim { fields["trim"] = .text(trim) }
        if let keptTurns { fields["keptTurns"] = .integer(Int64(keptTurns)) }
        if let droppedTurns { fields["droppedTurns"] = .integer(Int64(droppedTurns)) }
        if let budgetTokens { fields["budgetTokens"] = .integer(Int64(budgetTokens)) }
        Logs.emit("assistant.run", category: .app, level: .notice, fields: fields)
    }
}

private enum Resolution {
    case selection(Selection)

    case unavailable(AssistantUnavailableReason)

    var availability: AssistantAvailability {
        switch self {
        case let .selection(selection):
            .available(source: selection.source)

        case let .unavailable(reason):
            .unavailable(reason: reason)
        }
    }
}

private enum Selection: Sendable {
    case system
    case custom(AssistantEndpoint)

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
            return .unavailable(.disabled)
        }

        if preferences.source == .custom {
            return switch AssistantEndpoint.resolve(preferences.endpointURL) {
            case let .success(endpoint):
                .selection(.custom(endpoint))

            case let .failure(problem):
                .unavailable(problem.reason)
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
                    return .unavailable(reason)
                }
            }
        #endif
        return .unavailable(.requiresAppleIntelligence)
    }
}

extension AssistantClient {
    public static let liveValue = Self(
        availability: {
            Selection.resolve(AssistantPreferences.shared).availability
        },
        respond: { context in
            try await Self.respond(context)
        },
        extractFilter: { query, localeIdentifier in
            try await Logs.withSpan("assistant.extractFilter", category: .app) { _ in
                try await Self.extract(query, localeIdentifier: localeIdentifier)
            }
        },
    )

    private static func respond(_ context: AssistantContext) async throws -> AsyncThrowingStream<String, any Error> {
        switch Selection.resolve(AssistantPreferences.shared) {
        case let .selection(.custom(endpoint)):
            return customRespond(context, endpoint: endpoint, operation: .respond)

        case .selection(.system):
            #if canImport(FoundationModels)
                if #available(anyAppleOS 26.0, *) {
                    return await systemRespond(context)
                }
            #endif

            throw AssistantFailure.unavailable

        case let .unavailable(reason):
            throw reason.failure
        }
    }

    private static func extract(_ query: String, localeIdentifier: String) async throws -> ArchiveFilterSpec {
        let context = AssistantContext(
            systemPrompt: ArchiveFilterSpec.extractionPrompt(localeIdentifier: localeIdentifier),
            history: [AssistantTurn(role: .user, content: query)],
        )
        switch Selection.resolve(AssistantPreferences.shared) {
        case let .selection(.custom(endpoint)):
            var text = ""
            for try await part in customRespond(context, endpoint: endpoint, operation: .extractFilter) {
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

        case let .unavailable(reason):
            throw reason.failure
        }
    }

    private static func customRespond(
        _ context: AssistantContext,
        endpoint: AssistantEndpoint,
        operation: AssistantOperation,
    ) -> AsyncThrowingStream<String, any Error> {
        let run = AssistantRun(operation: operation, source: .custom, model: AssistantPreferences.shared.model)
        return stream { continuation in
            _ = try await trace(run) {
                try await continuation.yield(
                    Logs.withSpan(operation.span, category: .app) { _ in
                        try await CustomEndpoint(endpoint).reply(to: context)
                    },
                )
            }
        }
    }

    private static func trace<T>(_ run: AssistantRun, _ work: () async throws -> T) async throws -> T {
        do {
            let value = try await work()
            run.emit(outcome: "ok")
            return value
        } catch is CancellationError {
            run.emit(outcome: "cancelled")
            throw CancellationError()
        } catch {
            run.emit(outcome: "failed")
            throw error
        }
    }
}

#if canImport(FoundationModels)

    @available(anyAppleOS 26.0, *)
    private enum PromptBudget {
        static let windowTokens = 4_096

        static let replyTokens = 1_024

        static let summaryTokens = 512

        static var promptTokens: Int { windowTokens - replyTokens }

        struct Condensation: Sendable {
            let prompt: String
            let strategy: String
            let keptTurns: Int
            let droppedTurns: Int
            let budgetTokens: Int
        }

        static func condensed(_ context: AssistantContext, trim: AssistantContextTrim) async -> Condensation {
            let instructions = await tokens(of: context.systemPrompt)
            let full = context.history.map(rendered).joined(separator: "\n")
            let promptBudget = max(promptTokens - instructions, 0)
            if await tokens(of: full) + instructions <= promptTokens {
                return Condensation(
                    prompt: full,
                    strategy: "whole",
                    keptTurns: context.history.count,
                    droppedTurns: 0,
                    budgetTokens: promptBudget,
                )
            }

            var budget = promptBudget
            if trim == .summarize {
                budget = max(budget - summaryTokens, 0)
            }

            let (kept, dropped) = await split(context.history, budget: budget)
            var prompt = kept.joined(separator: "\n")
            var summarized = false
            if trim == .summarize, !dropped.isEmpty, let summary = await summarize(dropped) {
                let head = "Earlier conversation summary:\n" + clip(summary, to: summaryTokens, from: .leading)
                prompt = prompt.isEmpty ? head : head + "\n\n" + prompt
                summarized = true
            }

            return Condensation(
                prompt: prompt,
                strategy: summarized ? "summarize" : (dropped.isEmpty ? "clipOldest" : "dropOldest"),
                keptTurns: kept.count,
                droppedTurns: dropped.count,
                budgetTokens: budget,
            )
        }

        static func split(
            _ history: [AssistantTurn],
            budget: Int,
        ) async -> (kept: [String], dropped: [String]) {
            var kept: [String] = []
            var remaining = budget
            var index = history.count

            while index > 0 {
                let text = rendered(history[index - 1])
                let cost = await tokens(of: text)
                if cost > remaining {
                    break
                }
                remaining -= cost
                kept.append(text)
                index -= 1
            }

            var dropped = history[..<index].map { rendered($0) }

            if kept.isEmpty, index > 0, remaining > 0 {
                kept.append(clip(rendered(history[index - 1]), to: remaining, from: .trailing))
                dropped = history[..<(index - 1)].map { rendered($0) }
            }

            return (kept.reversed(), dropped)
        }

        static func summarize(_ dropped: [String]) async -> String? {
            let input = clip(
                dropped.joined(separator: "\n"),
                to: promptTokens - summaryTokens,
                from: .trailing,
            )
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                Summarize the earlier part of this conversation in at most five sentences. Keep every name, path, format, and preference the user stated. Reply with the summary only.
                """,
            )
            do {
                return try await session.respond(to: input).content
            } catch {
                Logs.emit(
                    "assistant.summaryFailed",
                    category: .app,
                    level: .warning,
                    message: "The conversation summary failed; the older turns were dropped instead.",
                    error: error,
                )
                return nil
            }
        }

        static func tokens(of text: String) async -> Int {
            if #available(anyAppleOS 26.4, *) {
                if let counted = try? await SystemLanguageModel.default.tokenCount(for: text),
                   counted > 0 {
                    return counted
                }
            }
            return text.count
        }

        static func clip(_ text: String, to budget: Int, from side: Side) -> String {
            guard budget > 0 else {
                return ""
            }
            guard text.count > budget else {
                return text
            }

            return switch side {
            case .leading:
                String(text.prefix(budget))

            case .trailing:
                String(text.suffix(budget))
            }
        }

        enum Side {
            case leading
            case trailing
        }

        static func rendered(_ turn: AssistantTurn) -> String {
            switch turn.role {
            case .user:
                "User: \(turn.content)"

            case .assistant:
                "Assistant: \(turn.content)"
            }
        }
    }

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

    @available(anyAppleOS 26.0, *)
    extension AssistantClient {
        private static func systemRespond(_ context: AssistantContext) async -> AsyncThrowingStream<String, any Error> {
            let trim = AssistantPreferences.shared.contextTrim
            let condensation = await PromptBudget.condensed(context, trim: trim)
            let run = AssistantRun(
                operation: .respond,
                source: .system,
                model: "on-device",
                trim: trim.rawValue,
                strategy: condensation.strategy,
                keptTurns: condensation.keptTurns,
                droppedTurns: condensation.droppedTurns,
                budgetTokens: condensation.budgetTokens,
            )
            return stream { continuation in
                try await trace(run) {
                    try await Logs.withSpan("assistant.respond", category: .app) { _ in
                        let session = LanguageModelSession(
                            model: SystemLanguageModel.default,
                            instructions: context.systemPrompt,
                        )
                        for try await snapshot in session.streamResponse(to: condensation.prompt) {
                            continuation.yield(snapshot.content)
                        }
                    }
                }
            }
        }

        private static func guidedExtract(_ query: String) async throws -> ArchiveFilterSpec {
            let run = AssistantRun(operation: .extractFilter, source: .system, model: "on-device")
            return try await trace(run) {
                let session = LanguageModelSession(
                    model: SystemLanguageModel.default,
                    instructions: ArchiveFilterSpec.guidedExtractionPrompt,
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
        }
    }
#endif
