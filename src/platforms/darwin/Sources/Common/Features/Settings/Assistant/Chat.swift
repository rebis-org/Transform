public import Backend
public import SwiftUI
import Foundation
import Macros
import Shared

extension EnvironmentValues {
    @Entry public var assistant: AssistantClient?
}

package func settingsAssistantPrompt(locale: Locale, scope: SettingsScope) -> String {
    let catalog = SettingsSearchIndex.entries
        .lazy
        .filter { $0.scope <= scope }
        .map { entry in
            let title = entry.sectionKey.map { Localization.string($0, locale: locale) }
                ?? Localization.resource(entry.pane.title, locale: locale)
            let options = entry.optionKeys(in: scope)
                .lazy
                .map { Localization.string($0, locale: locale) }
                .joined(separator: ", ")
            return options.isEmpty
                ? "- \(title)"
                : "- \(title): \(options)"
        }
        .joined(separator: "\n")

    return """
    You are the built-in assistant of Transform, an archive utility for macOS and iOS (zip, tar, 7z, rar and more). You help the user understand the app's settings. Answer in the user's language, plainly and concisely (under 150 words). When a setting exists in the catalog below, explain what it controls and where it lives (pane > section); say you are not sure rather than inventing behavior for anything not listed.

    Settings catalog (pane > section: options):
    \(catalog)
    """
}

package enum AssistantConnectionPhase: Equatable, Sendable {
    case idle
    case verifying
    case connected
    case failed(AssistantFailure)
}

@MemberwiseInit(access: "package")
@MainActor
@Observable
package final class SettingsAssistantModel {
    package private(set) var turns: [AssistantTurn] = []

    private let assistant: AssistantClient
    private let locale: Locale

    private let scope: SettingsScope
    private let registry: TaskRegistry<RegistryKey> = TaskRegistry()

    package enum RegistryKey: Hashable, Sendable {
        case respond
        case verify
    }

    package func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        turns.append(AssistantTurn(role: .user, content: trimmed))
        let history = turns
        let answerIndex = turns.count
        turns.append(AssistantTurn(role: .assistant, content: ""))

        let assistant = assistant
        let prompt = settingsAssistantPrompt(locale: locale, scope: scope)
        registry.spawn(.respond, priority: .userInitiated) { [weak self] in
            do {
                let stream = try await assistant.respond(AssistantContext(
                    systemPrompt: prompt,
                    history: history,
                ))
                var accumulated = ""
                for try await part in stream {
                    accumulated += part
                    await self?.setAnswer(answerIndex, accumulated)
                }

                if Task.isCancelled {
                    await self?.setAnswer(answerIndex, #localized("common.cancel"))
                }
            } catch is CancellationError {
                await self?.setAnswer(answerIndex, #localized("common.cancel"))
            } catch {
                await self?.setAnswer(
                    answerIndex,
                    #localized("settings.assistantAnswerFailed", AssistantFailure(error).text),
                )
            }
        }
    }

    @MainActor
    private func setAnswer(_ index: Int, _ content: String) {
        guard turns.indices.contains(index) else { return }

        turns[index] = AssistantTurn(role: .assistant, content: content)
    }

    package private(set) var phase: AssistantConnectionPhase = .idle
    package private(set) var models: [String] = []

    package func reset() {
        phase = .idle
        models = []
    }

    package func verify(_ endpointText: String, token: String, usingChat: Bool) {
        switch AssistantEndpoint.resolve(endpointText) {
        case let .failure(problem):
            phase = .failed(.endpoint(problem))
            models = []

        case let .success(endpoint):
            phase = .verifying
            models = []
            registry.spawn(.verify, priority: .userInitiated) { [weak self] in
                do {
                    let models = try await (usingChat
                        ? AssistantClient.probe(endpoint: endpoint, token: token)
                        : AssistantClient.fetchModels(endpoint: endpoint, token: token))
                    guard !models.isEmpty else { throw AssistantFailure.noModels }
                    guard AssistantCredential.store(token, for: endpoint) else {
                        await self?.settle(.failed(.credentialUnavailable), models: [])
                        return
                    }

                    await self?.settle(.connected, models: models)
                } catch is CancellationError {
                } catch {
                    await self?.settle(.failed(AssistantFailure(error)), models: [])
                }
            }
        }
    }

    @MainActor
    private func settle(_ newPhase: AssistantConnectionPhase, models: [String]) {
        phase = newPhase
        self.models = models
    }
}

extension AssistantUnavailableReason {
    var localizationKey: String {
        switch self {
        case .disabled:
            "assistant.disabled"

        case .invalidEndpoint:
            "assistant.invalidEndpoint"

        case .insecureRemoteEndpoint:
            "assistant.insecureRemoteEndpoint"

        case .endpointIncludesRoute:
            "assistant.endpointIncludesRoute"

        case .appleIntelligenceDisabled:
            "assistant.appleIntelligenceDisabled"

        case .modelNotReady:
            "assistant.modelNotReady"

        case .deviceNotEligible:
            "assistant.deviceNotEligible"

        case .systemUnavailable:
            "assistant.systemUnavailable"

        case .requiresAppleIntelligence:
            "assistant.requiresAppleIntelligence"
        }
    }
}

extension AssistantFailure {
    var text: String {
        switch self {
        case .unavailable:
            #localized("assistant.systemUnavailable")

        case let .endpoint(problem):
            #localized(problem.reason.localizationKey)

        case .unreachable:
            #localized("assistant.failedUnreachable")

        case .requiresAuthentication:
            #localized("assistant.failedRequiresAuthentication")

        case let .endpointStatus(status):
            #localized("assistant.failedEndpointStatus", Int64(status))

        case .malformedReply:
            #localized("assistant.failedMalformedReply")

        case .noModels:
            #localized("assistant.failedNoModels")

        case .credentialUnavailable:
            #localized("assistant.failedCredential")
        }
    }
}

@MemberwiseInit(access: "internal")
struct AssistantEndpointDraft: Equatable, Sendable {
    let text: String

    var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canVerify: Bool {
        !trimmed.isEmpty
    }

    var resolved: AssistantEndpoint? {
        guard case let .success(endpoint) = AssistantEndpoint.resolve(trimmed) else { return nil }

        return endpoint
    }
}
