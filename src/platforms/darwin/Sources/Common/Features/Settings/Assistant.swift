public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared
import Substrate

enum AssistantPane {
    static let search = PaneSearch(
        keywords: [
            "assistant", "apple", "intelligence", "on-device", "model", "endpoint", "openai",
            "local", "llm", "help", "ask", "context", "limit", "summarize", "summary", "truncate",
        ],
    )
}

enum AssistantSections {
    static let assistantEnabled = SettingsRow(
        "settings.showAssistant",
        id: "settings.assistant.enabled",
    )

    static let enabled = SettingsSection(
        pane: .assistant,
        key: "settings.assistant",
        rows: [assistantEnabled],
        keyNames: [AssistantPreferences.Key.enabledName],
        domain: .shared,
    )

    static let connectionSource = SettingsRow(
        "settings.assistant",
        id: "settings.assistant.connection.source",
    )
    static let connectionContextTrim = SettingsRow(
        "settings.contextTrim",
        id: "settings.assistant.connection.contextTrim",
    ) { $0.assistant.source == .system }
    static let connectionEndpoint = SettingsRow(
        "settings.endpointUrl",
        id: "settings.assistant.connection.endpoint",
    ) { $0.assistant.source == .custom }
    static let connectionModel = SettingsRow(
        "settings.model",
        id: "settings.assistant.connection.model",
    ) { $0.assistant.source == .custom }
    static let connectionAuthorization = SettingsRow(
        "settings.authorization",
        id: "settings.assistant.connection.authorization",
    ) { $0.assistant.source == .custom }

    static let connection = SettingsSection(
        pane: .assistant,
        key: "settings.assistantConnection",
        rows: [
            connectionSource,
            connectionContextTrim,
            connectionEndpoint,
            connectionModel,
            connectionAuthorization,
        ],
        keyNames: [
            AssistantPreferences.Key.sourceName,
            AssistantPreferences.Key.endpointURLName,
            AssistantPreferences.Key.modelName,
            AssistantPreferences.Key.contextTrimName,
        ],
        domain: .shared,
    )
}

private struct AssistantModelKey: Hashable {
    let locale: Locale
    let scope: SettingsScope
}

package struct AssistantSettingsPane: View {
    @Environment(\.assistant)
    private var assistant
    @Environment(\.locale)
    private var locale

    let scope: SettingsScope

    @Bindable private var settings: SettingsModel
    @State private var assistantModel: SettingsAssistantModel?

    package init(model: SettingsModel, scope: SettingsScope) {
        settings = model
        self.scope = scope
    }

    package var body: some View {
        SettingsPaneView {
            Form {
                Section {
                    Toggle(
                        #localized(AssistantSections.assistantEnabled.key),
                        isOn: $settings.settings.assistant.enabled,
                    )
                    .settingsRow(AssistantSections.assistantEnabled)
                } header: {
                    SettingsSectionHeader(AssistantSections.enabled)
                } footer: {
                    Text(#localized("settings.offAssistantAppearsAnywhereAppAnswers"))
                }

                if settings.settings.assistant.enabled, let assistantModel {
                    SettingsAssistantConfiguration(model: assistantModel, settings: settings)
                }
            }
            .groupedForm()
        }

        .task(id: AssistantModelKey(locale: locale, scope: scope)) {
            assistantModel = SettingsAssistantModel(
                assistant: assistant ?? .liveValue,
                locale: locale,
                scope: scope,
            )
        }
    }
}

@MemberwiseInit(access: "package")
package struct SettingsAssistantSheet: View {
    let initialQuestion: String
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void

    let scope: SettingsScope
    let source: AssistantSource
    @State private var model: SettingsAssistantModel?
    @Environment(\.assistant)
    private var assistant
    @Environment(\.locale)
    private var locale
    @State private var draft = ""
    @State private var availability: AssistantAvailability?

    package var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if case let .unavailable(reason) = availability {
                    ContentUnavailableView {
                        Label {
                            Text(#localized("settings.assistantUnavailable"))
                        } icon: {
                            Image(systemName: "sparkles")
                        }
                    } description: {
                        Text(#localized(reason.localizationKey))
                    } actions: {
                        Button(#localized("settings.openAssistantSettings")) {
                            onDismiss()
                            onOpenSettings()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    conversation
                }
            }
            .navigationTitle(#localized("settings.settingsAssistant"))
            #if os(iOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(#localized("common.close")) { onDismiss() }
                    }
                }
            #endif
        }
        .frame(minWidth: Dimensions.SettingsSheet.minWidth, idealWidth: Dimensions.SettingsSheet.idealWidth)
        .frame(minHeight: 420, idealHeight: 540)
        #if os(macOS)

            .safeAreaInset(edge: .bottom) {
                HStack {
                    Spacer()
                    Button(#localized("common.done"), action: onDismiss)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("settings.assistant.done")
                }
                .padding()
            }
        #endif
            .task {
                if model == nil, let assistant {
                    model = SettingsAssistantModel(assistant: assistant, locale: locale, scope: scope)
                }
                if let availability = await assistant?.availability() {
                    self.availability = availability
                }
                guard case .available = availability else { return }

                let question = initialQuestion.trimmingCharacters(in: .whitespaces)
                guard !question.isEmpty else { return }

                model?.ask(question)
            }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if source == .custom {
                Text(#localized("settings.answersComeConfiguredEndpointQuestionsSent"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, Dimensions.Layout.base)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                    ForEach(Array((model?.turns ?? []).enumerated()), id: \.offset) { _, turn in
                        SettingsAssistantBubble(turn: turn)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: Dimensions.Layout.base) {
                TextField(
                    #localized("settings.askFollowUp"),
                    text: $draft,
                )
                .textFieldStyle(.roundedBorder)
                .onSubmitUnlessComposing(send)

                Button(#localized("settings.send"), action: send)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || assistant == nil)
            }
            .padding()
        }
    }

    private func send() {
        model?.ask(draft)
        draft = ""
    }
}

private struct SettingsAssistantBubble: View {
    let turn: AssistantTurn

    var body: some View {
        HStack {
            if turn.role == .assistant {
                Spacer(minLength: 40)
            }
            Text(turn.content)
                .textSelection(.enabled)
                .padding(Dimensions.Layout.medium)
                .background(turn.role == .user ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 10))
                .foregroundStyle(turn.role == .user ? Color.white : Color.primary)
            if turn.role == .user {
                Spacer(minLength: 40)
            }
        }
    }
}

@MemberwiseInit(access: "internal")
struct SettingsAssistantConfiguration: View {
    let model: SettingsAssistantModel
    @Bindable private var settings: SettingsModel

    @State private var tokenDraft: String = ""

    private var preferences: AssistantPreferences {
        settings.settings.assistant.value
    }

    private var isVerifying: Bool {
        model.phase == .verifying
    }

    private var canVerify: Bool {
        AssistantEndpointDraft(text: preferences.endpointURL).canVerify
    }

    var body: some View {
        Section {
            Picker(#localized(AssistantSections.connectionSource.key), selection: $settings.settings.assistant.source) {
                Text(#localized("settings.appleIntelligence"))
                    .tag(AssistantSource.system)
                Text(#localized("settings.customEndpoint"))
                    .tag(AssistantSource.custom)
            }
            .settingsRow(AssistantSections.connectionSource)

            if AssistantSections.connectionContextTrim.isAvailable(in: settings.settings) {
                Picker(
                    #localized(AssistantSections.connectionContextTrim.key),
                    selection: $settings.settings.assistant.contextTrim,
                ) {
                    Text(#localized("settings.contextTrim.dropOldest"))
                        .tag(AssistantContextTrim.dropOldest)
                    Text(#localized("settings.contextTrim.summarize"))
                        .tag(AssistantContextTrim.summarize)
                }
                .settingsRow(AssistantSections.connectionContextTrim)
            }

            if AssistantSections.connectionEndpoint.isAvailable(in: settings.settings) {
                TextField(
                    #localized(AssistantSections.connectionEndpoint.key),
                    text: $settings.settings.assistant.endpointURL,
                    prompt: Text(verbatim: "http://127.0.0.1:8080/v1"),
                )
                .textFieldStyle(.roundedBorder)
                .settingsRow(AssistantSections.connectionEndpoint)
                TextField(
                    #localized(AssistantSections.connectionModel.key),
                    text: $settings.settings.assistant.model,
                    prompt: Text(verbatim: "my-local-model"),
                )
                .textFieldStyle(.roundedBorder)
                .settingsRow(AssistantSections.connectionModel)
                SecureField(
                    #localized(AssistantSections.connectionAuthorization.key),
                    text: $tokenDraft,
                    prompt: Text(verbatim: "sk-..."),
                )
                .textFieldStyle(.roundedBorder)
                .settingsRow(AssistantSections.connectionAuthorization)

                HStack {
                    Button(#localized("settings.loadModels")) {
                        model.verify(preferences.endpointURL, token: tokenDraft, usingChat: false)
                    }
                    .disabled(!canVerify || isVerifying)
                    .accessibilityIdentifier("settings.assistant.connection.loadModels")

                    Button(#localized("settings.testConnection")) {
                        model.verify(preferences.endpointURL, token: tokenDraft, usingChat: true)
                    }
                    .disabled(!canVerify || isVerifying)
                    .accessibilityIdentifier("settings.assistant.connection.testConnection")

                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                    }
                    switch model.phase {
                    case .idle, .verifying:
                        EmptyView()

                    case .connected:
                        Text(#localized("settings.connectionOkModelCount", Int64(model.models.count)))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case let .failed(failure):
                        Text(failure.text)
                            .font(.caption)
                            .foregroundStyle(Palette.destructive)
                    }
                }

                if !model.models.isEmpty, !isVerifying {
                    Picker(#localized("settings.discoveredModels"), selection: $settings.settings.assistant.model) {
                        ForEach(model.models, id: \.self) { discovered in
                            Text(verbatim: discovered).tag(discovered)
                        }
                    }
                    .accessibilityIdentifier("settings.assistant.connection.discoveredModel")
                }
            }
        } header: {
            SettingsSectionHeader(AssistantSections.connection)
        } footer: {
            if preferences.source == .custom {
                Text(#localized("settings.assistantConnectionFootnote"))
            }
        }
        .onAppear {
            tokenDraft = storedToken(for: preferences.endpointURL)
        }
        .onChange(of: preferences.endpointURL) { _, value in
            if let endpoint = AssistantEndpointDraft(text: value).resolved {
                tokenDraft = AssistantCredential.token(for: endpoint) ?? ""
            } else {
                tokenDraft = ""
            }
            model.reset()
        }
        .onChange(of: preferences.source) {
            model.reset()
        }
    }

    private func storedToken(for text: String) -> String {
        guard let endpoint = AssistantEndpointDraft(text: text).resolved else { return "" }

        return AssistantCredential.token(for: endpoint) ?? ""
    }
}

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
