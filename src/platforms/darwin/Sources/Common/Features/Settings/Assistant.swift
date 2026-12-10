public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared
import Substrate

enum AssistantPane {
    static let search = PaneSearch(
        optionKeys: ["settings.showAssistant"],
        keywords: ["assistant", "apple", "intelligence", "on-device", "model", "endpoint", "openai", "local", "llm", "help", "ask"],
    )
}

enum AssistantSections {
    static let enabled = SettingsSection(
        pane: .assistant,
        key: "settings.assistant",
        keyNames: [AssistantPreferences.Key.enabledName],
        domain: .shared,
    )

    static let connection = SettingsSection(
        pane: .assistant,
        key: "settings.assistantConnection",
        keyNames: [
            AssistantPreferences.Key.sourceName,
            AssistantPreferences.Key.endpointURLName,
            AssistantPreferences.Key.modelName,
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
                        #localized("settings.showAssistant"),
                        isOn: $settings.settings.assistant.enabled,
                    )
                    .accessibilityIdentifier("settings.assistant.enabled")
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

    package init(
        initialQuestion: String,
        scope: SettingsScope,
        onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        source: AssistantSource,
    ) {
        self.initialQuestion = initialQuestion
        self.scope = scope
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
        self.source = source
    }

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
            Picker(#localized("settings.assistant"), selection: $settings.settings.assistant.source) {
                Text(#localized("settings.appleIntelligence"))
                    .tag(AssistantSource.system)
                Text(#localized("settings.customEndpoint"))
                    .tag(AssistantSource.custom)
            }
            .accessibilityIdentifier("settings.assistant.connection.source")

            if preferences.source == .custom {
                TextField(
                    #localized("settings.endpointUrl"),
                    text: $settings.settings.assistant.endpointURL,
                    prompt: Text(verbatim: "http://127.0.0.1:8080/v1"),
                )
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings.assistant.connection.endpoint")
                TextField(
                    #localized("settings.model"),
                    text: $settings.settings.assistant.model,
                    prompt: Text(verbatim: "my-local-model"),
                )
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings.assistant.connection.model")
                SecureField(
                    #localized("settings.authorization"),
                    text: $tokenDraft,
                    prompt: Text(verbatim: "sk-..."),
                )
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings.assistant.connection.authorization")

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
