public import SwiftUI
import Backend
import Design
import Foundation
import Macros
import Shared

@MemberwiseInit
package struct GeneralSettingsPane: View {
    @Bindable private var model: SettingsModel

    package var body: some View {
        let appLanguage = model.settings.appLanguage
        let sendNotifications = model.settings.notifications.sendCompletionNotifications
        let notificationStatus = model.notificationAuthorizationStatus
        let cloudSyncPolicy = model.settings.cloudSyncPolicy
        let notificationPresentation = notificationStatusPresentation(notificationStatus)

        SettingsPaneView {
            Form {
                Section {
                    SettingsToggleRow(GeneralSections.interfaceModeScope, isOn: $model.settings.showsAllSettings, forcedKey: AppSettingsModel.Key.showsAllSettingsName)
                } header: {
                    SettingsSectionHeader(GeneralSections.interfaceMode)
                } footer: {
                    Text(#localized("settings.interfaceModeFootnote"))
                }

                Section {
                    Picker(#localized(GeneralSections.languageApplication.key), selection: Binding(
                        get: { appLanguage },
                        set: { model.setAppLanguage($0) },
                    )) {
                        ForEach(Language.allCases, id: \.self) { language in
                            Text(language.displayName(locale: Language.uiLocale))
                                .tag(language)
                        }
                    }
                    .disabledIfForced(AppSettingsModel.Key.appLanguageName, in: .standard)
                    .settingsRow(GeneralSections.languageApplication)
                } header: {
                    SettingsSectionHeader(GeneralSections.language)
                } footer: {
                    Text(#localized("settings.language.restartRequired"))
                }

                #if canImport(AppKit)
                    WindowSettingsSection(model: model)
                #endif
                #if canImport(AppKit)
                    AppIconSettingsSection()
                #endif

                #if canImport(AppKit)
                    Section {
                        SettingsToggleRow(GeneralSections.behaviorRevealResults, isOn: $model.settings.revealInFinderAfterCompletion, forcedKey: AppSettingsModel.Key.revealInFinderAfterCompletionName)

                        SettingsToggleRow(
                            GeneralSections.behaviorRememberRecents,
                            isOn: Binding(
                                get: { model.settings.rememberRecentArchives },
                                set: { model.setRememberRecentArchives($0) },
                            ),
                            forcedKey: AppSettingsModel.Key.rememberRecentArchivesName,
                        )
                    } header: {
                        SettingsSectionHeader(GeneralSections.behavior)
                    }
                #else
                    Section {
                        SettingsToggleRow(GeneralSections.behaviorRememberRecents, isOn: $model.settings.rememberRecentArchives, forcedKey: AppSettingsModel.Key.rememberRecentArchivesName)
                    } header: {
                        SettingsSectionHeader(GeneralSections.behavior)
                    }
                #endif

                Section {
                    SettingsToggleRow(
                        GeneralSections.notificationsEnabled,
                        isOn: Binding(
                            get: { sendNotifications },
                            set: { model.setCompletionNotifications($0) },
                        ),
                        forcedKey: NotificationPreferences.Key.sendCompletionNotificationsName,
                    )
                    SettingsToggleRow(GeneralSections.notificationsFeedback, isOn: $model.settings.tasks.showsCompletionFeedback, forcedKey: TaskLifecyclePreferences.Key.showsCompletionFeedbackName)
                    ValueRow(#localized("settings.diagnostics.notificationPermission")) {
                        HStack(spacing: Dimensions.Layout.base) {
                            Text(#localized(notificationPresentation.key))
                                .foregroundStyle(notificationPresentation.color)
                            switch notificationStatus {
                            case .notDetermined:
                                Button(#localized("settings.diagnostics.requestPermission")) { model.requestNotificationAuthorization() }
                                    .accessibilityIdentifier("settings.general.notifications.requestPermission")

                            case .denied:
                                Button(#localized("settings.diagnostics.openSystemSettings")) { model.openNotificationSystemSettings() }
                                    .accessibilityIdentifier("settings.general.notifications.openSystemSettings")

                            default:
                                EmptyView()
                            }
                        }
                    }
                } header: {
                    SettingsSectionHeader(GeneralSections.notifications)
                }
                .task { model.refreshNotificationAuthorization() }

                Section {
                    SettingsToggleRow(GeneralSections.progressHud, isOn: $model.settings.progress.showsHUD, forcedKey: TaskProgressPreferences.Key.showsHUDName)

                    SettingsToggleRow(GeneralSections.progressThroughput, isOn: $model.settings.progress.showsThroughputChart, forcedKey: TaskProgressPreferences.Key.showsThroughputChartName)

                    if model.settings.showsAllSettings,
                       GeneralSections.progressSamples.isAvailable(in: model.settings) {
                        StepperValueRow(#localized(GeneralSections.progressSamples.key), value: $model.settings.progress.sampleCount, in: TaskProgressPreferences.sampleCountRange, step: StepperStep.count(
                            in: TaskProgressPreferences.sampleCountRange,
                        ))
                        .disabledIfForced(TaskProgressPreferences.Key.sampleCountName, in: .standard)
                        .settingsRow(GeneralSections.progressSamples)
                    }
                } header: {
                    SettingsSectionHeader(GeneralSections.progress)
                }

                Section {
                    Picker(#localized(GeneralSections.tasksCancelSuspended.key), selection: $model.settings.tasks.suspendedCancelConfirmation) {
                        Text(#localized("settings.askRunning")).tag(SuspendedTaskCancelConfirmation.followRunning)
                        Text(#localized("settings.cancelImmediately")).tag(SuspendedTaskCancelConfirmation.immediate)
                    }
                    .disabledIfForced(TaskLifecyclePreferences.Key.suspendedCancelConfirmationName, in: .standard)
                    .settingsRow(GeneralSections.tasksCancelSuspended)

                    Picker(#localized(GeneralSections.tasksRecovery.key), selection: $model.settings.tasks.suspendedRecovery) {
                        Text(#localized("settings.waitMeResumeThem")).tag(SuspendedTaskRecovery.waitForClaim)
                        Text(#localized("settings.resumeThemAutomatically")).tag(SuspendedTaskRecovery.autoResume)
                    }
                    .disabledIfForced(TaskLifecyclePreferences.Key.suspendedRecoveryName, in: .standard)
                    .settingsRow(GeneralSections.tasksRecovery)

                    Picker(#localized(GeneralSections.tasksKeychain.key), selection: keychainAccessibilityBinding) {
                        Text(#localized("settings.accessibleFirstUnlock")).tag(KeychainAccessibility.afterFirstUnlock)
                        Text(#localized("settings.unlockedDevice")).tag(KeychainAccessibility.whenUnlockedThisDeviceOnly)
                    }
                    .settingsRow(GeneralSections.tasksKeychain)
                } header: {
                    SettingsSectionHeader(GeneralSections.tasks)
                }

                #if canImport(UIKit)
                    FabSettingsSection(model: model)
                #endif

                #if canImport(UIKit)
                    Section {
                        SettingsToggleRow(GeneralSections.privacyOverlay, isOn: $model.settings.security.showsPrivacyOverlay, forcedKey: SecurityPreferences.Key.showsPrivacyOverlayName, domain: .shared)
                    } header: {
                        SettingsSectionHeader(GeneralSections.privacy)
                    }
                #endif
                Section {
                    SettingsToggleRow(GeneralSections.icloudSync, isOn: $model.settings.cloudSyncPolicy.isEnabled, forcedKey: AppSettingsModel.Key.cloudSyncPolicyName)

                    SettingsToggleRow(GeneralSections.icloudLanguage, isOn: cloudGroupBinding(.language), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, isDisabled: !cloudSyncPolicy.isEnabled)

                    SettingsToggleRow(GeneralSections.icloudShortcuts, isOn: cloudGroupBinding(.shortcuts), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, isDisabled: !cloudSyncPolicy.isEnabled)

                    SettingsToggleRow(GeneralSections.icloudFab, isOn: cloudGroupBinding(.fab), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, isDisabled: !cloudSyncPolicy.isEnabled)

                    SettingsToggleRow(GeneralSections.icloudPresets, isOn: cloudGroupBinding(.presets), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, isDisabled: !cloudSyncPolicy.isEnabled)

                    SettingsToggleRow(GeneralSections.icloudExclusions, isOn: cloudGroupBinding(.exclusions), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, isDisabled: !cloudSyncPolicy.isEnabled)
                } header: {
                    SettingsSectionHeader(GeneralSections.icloud)
                } footer: {
                    Text(#localized("icloud.sync.footnote"))
                }

                Section {
                    SettingsToggleRow(GeneralSections.cacheCleanup, isOn: $model.settings.cache.automaticCleanupEnabled, forcedKey: CachePreferences.Key.automaticCleanupEnabledName)

                    if GeneralSections.cacheMaxAge.isAvailable(in: model.settings) {
                        StepperValueRow(#localized(GeneralSections.cacheMaxAge.key), value: $model.settings.cache.maxAgeDays, in: 1 ... 365, step: StepperStep.duration(in: 1 ... 365)) { days in
                            Text(verbatim: Formatting.quantity(days, #localized("settings.unit.days")))
                        }
                        .disabledIfForced(CachePreferences.Key.maxAgeDaysName, in: .standard)
                        .settingsRow(GeneralSections.cacheMaxAge)
                    }
                } header: {
                    SettingsSectionHeader(GeneralSections.cache)
                }

                if model.settings.showsAllSettings {
                    SearchIndexSettingsSection(model: model)
                    SearchRelevanceSettingsSection(model: model)
                }
            }
            .groupedForm()
        }
    }

    private func cloudGroupBinding(_ group: CloudSyncGroup) -> Binding<Bool> {
        Binding(
            get: { model.settings.cloudSyncPolicy[group] },
            set: { enabled in
                var policy = model.settings.cloudSyncPolicy
                policy[group] = enabled
                model.settings.cloudSyncPolicy = policy
            },
        )
    }

    private func notificationStatusPresentation(_ status: Authorization) -> (key: String, color: Color) {
        switch status {
        case .notDetermined:
            ("settings.diagnostics.permissionNotDetermined", .secondary)

        case .denied:
            ("settings.diagnostics.permissionDenied", Palette.destructive)

        default:
            ("settings.diagnostics.permissionGranted", Palette.success)
        }
    }

    private var keychainAccessibilityBinding: Binding<KeychainAccessibility> {
        $model.settings.security.taskPasswords
    }
}

enum GeneralSections {
    static let interfaceModeScope = SettingsRow(
        "settings.scope.standard",
        id: "settings.general.interfaceMode",
    )

    static let interfaceMode = SettingsSection(
        pane: .general,
        key: "settings.interfaceMode",
        rows: [interfaceModeScope],
        keywords: ["interface", "mode", "scope", "standard", "streamlined"],
        keyNames: AppSettingsModel.Key.scopeKeyNames,
    )

    #if canImport(AppKit)
        static let behaviorRevealResults = SettingsRow(
            "settings.revealResultsFinderCompletion",
            id: "settings.general.revealResults",
        )
    #endif

    static let behaviorRememberRecents = SettingsRow(
        "settings.rememberRecentlyOpenedArchives",
        id: "settings.general.rememberRecentArchives",
    )

    static let behavior: SettingsSection = {
        var rows = [behaviorRememberRecents]
        var keywords = ["recent", "archives"]
        #if canImport(AppKit)
            rows.insert(behaviorRevealResults, at: 0)
            keywords += ["reveal", "finder"]
        #endif
        return SettingsSection(
            pane: .general,
            key: "settings.behavior",
            rows: rows,
            keywords: keywords,
            keyNames: { AppSettingsModel.behaviorKeyNames },
            domain: .standard,
        )
    }()

    static let languageApplication = SettingsRow(
        "settings.language.applicationLanguage",
        id: "settings.general.language",
    )

    static let language = SettingsSection(
        pane: .general,
        key: "settings.language.title",
        rows: [languageApplication],
        keywords: ["localization", "locale", "system"],
        keyNames: { AppSettingsModel.languageKeyNames + [AppSettingsModel.appleLanguagesKey] },
        domain: .standard,
    )

    static let icloudSync = SettingsRow("icloud.sync", id: "settings.general.icloud.sync")
    static let icloudLanguage = SettingsRow("icloud.group.language", id: "settings.general.icloud.language")
    static let icloudShortcuts = SettingsRow("icloud.group.shortcuts", id: "settings.general.icloud.shortcuts")
    static let icloudFab = SettingsRow("icloud.group.fab", id: "settings.general.icloud.fab")
    static let icloudPresets = SettingsRow("icloud.group.presets", id: "settings.general.icloud.presets")
    static let icloudExclusions = SettingsRow("icloud.group.exclusions", id: "settings.general.icloud.exclusions")

    static let icloud = SettingsSection(
        pane: .general,
        key: "icloud.sync",
        rows: [icloudSync, icloudLanguage, icloudShortcuts, icloudFab, icloudPresets, icloudExclusions],
        keywords: ["icloud", "sync", "cloud", "device", "language", "shortcuts", "fab", "presets", "exclusions"],
        keyNames: AppSettingsModel.Key.cloudSyncKeyNames,
    )

    static let cacheCleanup = SettingsRow(
        "settings.automaticallyCleanUpTemporaryFiles",
        id: "settings.general.cache.automaticCleanup",
    )

    static let cacheMaxAge = SettingsRow(
        "settings.deleteFilesOlderThan",
        id: "settings.general.cache.maxAgeDays",
    ) { $0.cache.automaticCleanupEnabled }

    static let cache = SettingsSection(
        pane: .general,
        key: "settings.cache",
        rows: [cacheCleanup, cacheMaxAge],
        keywords: ["cleanup", "temporary", "files", "age"],
        keyNames: CachePreferences.Key.observedKeyNames,
    )

    static let notificationsEnabled = SettingsRow(
        "settings.taskCompletionNotifications",
        id: "settings.general.notifications.enabled",
    )

    static let notificationsFeedback = SettingsRow(
        "settings.completionFeedback",
        id: "settings.general.completionFeedback",
    )

    static let notifications = SettingsSection(
        pane: .general,
        key: "settings.notifications",
        rows: [notificationsEnabled, notificationsFeedback],
        terms: [
            "settings.diagnostics.notificationPermission",
            "settings.diagnostics.requestPermission",
            "settings.diagnostics.openSystemSettings",
        ],
        keywords: ["notification", "completion", "banner", "permission", "feedback"],
        keyNames: NotificationPreferences.Key.observedKeyNames + [TaskLifecyclePreferences.Key.showsCompletionFeedbackName],
    )

    static let progressHud = SettingsRow(
        "settings.showProgressHud",
        id: "settings.general.progress.hud",
    )

    static let progressThroughput = SettingsRow(
        "settings.showThroughputChart",
        id: "settings.general.progress.throughputChart",
    )

    static let progressSamples = SettingsRow(
        "settings.chartSamples",
        id: "settings.general.progress.chartSamples",
        scope: .standard,
    ) { $0.progress.showsThroughputChart }

    static let progress = SettingsSection(
        pane: .general,
        key: "settings.progress",
        rows: [progressHud, progressThroughput, progressSamples],
        keywords: ["hud", "throughput", "chart", "samples"],
        keyNames: TaskProgressPreferences.Key.observedKeyNames,
    )

    static let tasksCancelSuspended = SettingsRow(
        "settings.cancelingPausedTask",
        id: "settings.general.tasks.cancelSuspended",
    )

    static let tasksRecovery = SettingsRow(
        "settings.reopeningUnfinishedTasks",
        id: "settings.general.tasks.recovery",
    )

    static let tasksKeychain = SettingsRow(
        "settings.savedTaskPasswords",
        id: "settings.general.tasks.keychainAccessibility",
    )

    static let tasks = SettingsSection(
        pane: .general,
        key: "settings.tasks",
        rows: [tasksCancelSuspended, tasksRecovery, tasksKeychain],
        keywords: [
            "suspend", "resume", "cancel", "suspended", "recovery", "restart", "unfinished",
            "passwords", "keychain",
        ],
        keyNames: TaskLifecyclePreferences.Key.observedKeyNames,
    )

    #if canImport(UIKit)
        static let privacyOverlay = SettingsRow(
            "settings.privacyOverlay",
            id: "settings.general.security.privacyOverlay",
        )

        static let privacy = SettingsSection(
            pane: .general,
            key: "settings.security",
            rows: [privacyOverlay],
            keywords: ["privacy", "overlay"],
            keyNames: SecurityPreferences.Key.privacyKeyNames,
            domain: .shared,
        )
    #endif

    static let all: [SettingsSection] = {
        var sections: [SettingsSection] = [interfaceMode, language]
        #if canImport(AppKit)
            sections.append(window)
            sections.append(appIcon)
        #endif
        sections.append(behavior)
        sections.append(notifications)
        sections.append(progress)
        sections.append(tasks)
        #if canImport(UIKit)
            sections.append(fab)
            sections.append(privacy)
        #endif
        sections.append(icloud)
        sections.append(cache)
        sections.append(searchIndex)
        sections.append(searchRelevance)
        return sections
    }()
}

#if canImport(AppKit)
    public import SwiftUI
    import Backend
    import Macros
    import Shared

    @MemberwiseInit(access: "internal")
    struct WindowSettingsSection: View {
        @Bindable private var model: SettingsModel
        @State private var confirmsFrameReset: Bool = false

        var body: some View {
            Section {
                SettingsToggleRow(
                    GeneralSections.windowShowsAtLaunch,
                    isOn: $model.settings.showsWorkbenchWindowAtLaunch,
                    forcedKey: AppSettingsModel.Key.showsWorkbenchWindowAtLaunchName,
                )

                SettingsToggleRow(
                    GeneralSections.windowRemembersFrame,
                    isOn: $model.settings.window.remembersFrame,
                    forcedKey: AppSettingsModel.Key.rememberMainWindowFrameName,
                )
            } header: {
                SettingsSectionHeader(GeneralSections.window) {
                    Button(#localized("settings.resetWindow")) { confirmsFrameReset = true }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(!model.settings.window.remembersFrame || model.settings.window.frameString == nil)
                        .accessibilityIdentifier("settings.general.window.resetFrame")
                }
            } footer: {
                EmptyView()
            }
            .alert(#localized("settings.resetWindow"), isPresented: $confirmsFrameReset) {
                Button(#localized("settings.reset"), role: .destructive) { model.resetMainWindowFrame() }
                    .accessibilityIdentifier("settings.general.window.confirmReset")
                Button(#localized("common.cancel"), role: .cancel) {}
                    .accessibilityIdentifier("settings.general.window.cancelReset")
            }
        }
    }

    extension GeneralSections {
        static let windowShowsAtLaunch = SettingsRow(
            "settings.window.showsAtLaunch",
            id: "settings.general.window.showsAtLaunch",
        )

        static let windowRemembersFrame = SettingsRow(
            "settings.rememberMainWindowSizePosition",
            id: "settings.general.window.rememberFrame",
        )

        static let window = SettingsSection(
            pane: .general,
            key: "settings.window.section",
            rows: [windowShowsAtLaunch, windowRemembersFrame],
            terms: ["settings.resetWindow"],
            keywords: ["window", "size", "position", "tabbing", "toolbar", "launch", "quit", "frame"],
            keyNames: { AppSettingsModel.windowKeyNames },
            domain: .standard,
        )
    }
#endif
#if canImport(UIKit)
    public import SwiftUI
    import Backend
    import Macros
    import Shared

    @MemberwiseInit
    package struct FabSettingsSection: View {
        @Bindable private var model: SettingsModel

        package var body: some View {
            let items = FabAction.sanitize(model.settings.fabItems)

            Section {
                Picker(
                    #localized(GeneralSections.fabDefaultAction.key),
                    selection: $model.settings.fabDefaultAction,
                ) {
                    ForEach(FabAction.allCases, id: \.self) { action in
                        Text(fabActionLabel(action)).tag(action)
                    }
                }
                .disabledIfForced(AppSettingsModel.Key.fabDefaultActionName, in: .standard)
                .settingsRow(GeneralSections.fabDefaultAction)

                ItemOrderEditor(
                    items: items,
                    itemsBinding: fabItemsBinding(items),
                    candidates: availableFabActions(items),
                    label: { token in
                        fabActionLabel(FabAction(rawValue: token) ?? .archive)
                    },
                    addItemTitle: "settings.fab.addItem",
                    isForced: model.settings.isForced(AppSettingsModel.Key.fabItemsName, in: .standard),
                    emptyFootnote: "settings.fab.emptyFootnote",
                    identifierPrefix: "settings.general.fab.items",
                )
            } header: {
                SettingsSectionHeader(GeneralSections.fab)
            }
        }

        private func fabItemsBinding(_ captured: [String]) -> Binding<[String]> {
            Binding(
                get: { captured },
                set: { model.settings.fabItems = FabAction.sanitize($0) },
            )
        }

        private func availableFabActions(_ current: [String]) -> [String] {
            FabAction.allCases.map(\.rawValue).filter { !current.contains($0) }
        }
    }

    extension GeneralSections {
        static let fabDefaultAction = SettingsRow(
            "settings.fab.defaultAction",
            id: "settings.general.fab.defaultAction",
        )

        static let fab = SettingsSection(
            pane: .general,
            key: "settings.fab.title",
            rows: [fabDefaultAction],
            terms: [
                "settings.fab.addItem",
                "settings.fab.emptyFootnote",
                "common.archive",
                "operation.unarchive",
                "common.compress",
                "operation.decompress",
            ],
            keywords: [
                "new", "fab", "button", "menu", "default", "action", "add",
                "archive", "unarchive", "compress", "decompress",
            ],
            keyNames: { AppSettingsModel.fabKeyNames },
            domain: .standard,
        )
    }

    private func fabActionLabel(_ action: FabAction) -> String {
        WorkbenchCommand(rawValue: action.rawValue)
            .map { #localized($0.menuLabelKey) } ?? action.rawValue
    }
#endif
#if canImport(AppKit)
    public import SwiftUI
    import AppKit
    import Backend
    import Design
    import Foundation
    import ImageIO
    import Macros
    import Shared
    import UniformTypeIdentifiers

    package struct AppIconSettingsSection: View {
        @State private var controller = AppIconController.shared
        @State private var isChoosingImage = false
        @State private var pendingRemoval: UUID?
        @State private var confirmsRemoveAll = false
        @State private var isShowingIconError = false
        @State private var iconError: AppIconError?
        @State private var pickedImageURL: URL?

        package var body: some View {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Dimensions.Layout.panel) {
                        AppIconCell(
                            choice: .standard,
                            isSelected: controller.current == .standard,
                            customImage: nil,
                        ) {
                            controller.select(.standard)
                        }

                        ForEach(controller.customIconIDs, id: \.self) { id in
                            AppIconCell(
                                choice: .custom,
                                isSelected: controller.selectedCustomIconID == id,
                                customImage: controller.image(for: id),
                            ) {
                                controller.selectCustom(id: id)
                            }
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    pendingRemoval = id
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .accessibilityHidden(true)
                                        .foregroundStyle(.secondary)
                                        .padding(Dimensions.Layout.compact)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("settings.general.appIcon.remove.\(id.uuidString)")
                            }
                        }
                    }
                    .padding(.vertical, Dimensions.Layout.small)
                }

                if controller.selectedCustomIconID != nil, controller.showsLowResolutionWarning {
                    HStack(spacing: Dimensions.Layout.base) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.warning)
                            .accessibilityHidden(true)
                        Text(#localized("settings.appIcon.warning.lowResolution"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.general.appIcon.warning")
                }

                ActionRow {
                    Button(#localized("settings.appIcon.chooseImage")) {
                        isChoosingImage = true
                    }
                    .accessibilityIdentifier("settings.general.appIcon.chooseImage")
                } trailing: {
                    Button(#localized("settings.appIcon.removeAllCustom"), role: .destructive) {
                        confirmsRemoveAll = true
                    }
                    .fixedSize()
                    .disabled(controller.customIconIDs.isEmpty)
                    .accessibilityIdentifier("settings.general.appIcon.removeAllCustom")
                }

                if controller.current == .custom {
                    Text(#localized("settings.appIcon.macNote"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            } header: {
                SettingsSectionHeader(GeneralSections.appIcon)
            }
            .onSharedDefaultsDrift {
                controller = AppIconController()
            }
            .fileImporter(
                isPresented: $isChoosingImage,

                allowedContentTypes: [.png, .jpeg, .tiff, .heic, .webP, .bmp],
            ) { result in
                guard case let .success(url) = result else { return }

                pickedImageURL = url
            }
            .task(id: pickedImageURL) {
                guard let url = pickedImageURL else { return }

                defer {
                    if pickedImageURL == url {
                        pickedImageURL = nil
                    }
                }
                let contents = await ChosenFileReader.shared.data(at: url)
                guard pickedImageURL == url else { return }
                guard let contents, let image = iconSourceImage(from: contents) else {
                    iconError = .decodeFailed
                    isShowingIconError = true
                    return
                }

                do {
                    _ = try controller.addCustom(image, sourceURL: url)
                } catch let error as AppIconError {
                    iconError = error
                    isShowingIconError = true
                } catch {
                    iconError = .decodeFailed
                    isShowingIconError = true
                }
            }
            .alert(
                #localized("settings.appIcon.error.title"),
                isPresented: $isShowingIconError,
                presenting: iconError,
            ) { _ in
                Button(#localized("common.ok"), role: .cancel) {}
            } message: { error in
                Text(iconErrorMessage(for: error))
            }
            .confirmationDialog(
                "settings.appIcon.removeCustom",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } },
                ),
            ) {
                Button(#localized("settings.appIcon.removeCustom"), role: .destructive) {
                    if let id = pendingRemoval {
                        controller.removeCustom(id: id)
                    }
                    pendingRemoval = nil
                }
                Button(#localized("common.cancel"), role: .cancel) {
                    pendingRemoval = nil
                }
            }
            .confirmationDialog(
                "settings.appIcon.removeAllCustom",
                isPresented: $confirmsRemoveAll,
            ) {
                Button(#localized("settings.appIcon.removeAllCustom"), role: .destructive) {
                    controller.removeAllCustoms()
                    confirmsRemoveAll = false
                }
                Button(#localized("common.cancel"), role: .cancel) {
                    confirmsRemoveAll = false
                }
            }
        }

        private func iconErrorMessage(for error: AppIconError) -> String {
            switch error {
            case .invalidFormat:
                #localized("settings.appIcon.error.invalidFormat")

            case .notSquare:
                #localized("settings.appIcon.error.notSquare")

            case let .tooSmall(minimum):
                #localized("settings.appIcon.error.tooSmall", minimum)

            case .decodeFailed:
                #localized("settings.appIcon.error.decodeFailed")
            }
        }
    }

    extension GeneralSections {
        static let appIcon = SettingsSection(
            pane: .general,
            key: "settings.appIcon.title",
            terms: [
                "settings.appIcon.standard",
                "settings.appIcon.custom",
                "settings.appIcon.chooseImage",
                "settings.appIcon.removeAllCustom",
            ],
            keywords: ["app", "icon", "dock", "image", "custom"],
            keyNames: [AppSettingsModel.Key.appIconChoice.name],
        )
    }

    private struct AppIconCell: View {
        let choice: AppIconChoice
        let isSelected: Bool
        let customImage: PlatformIcon?
        let onSelect: () -> Void

        var body: some View {
            Button(action: onSelect) {
                VStack(spacing: Dimensions.Layout.small) {
                    icon
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                    lineWidth: isSelected ? 2.5 : 1,
                                )
                        }
                        .overlay {
                            if choice == .custom, customImage != nil {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                                    .padding(Dimensions.Layout.small)
                            }
                        }
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                    Text(#localized(titleKey))
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("settings.general.appIcon.\(choice.id)")
        }

        private var icon: some View {
            let artwork: PlatformIcon? = switch choice {
            case .standard:
                NSApplication.shared.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)

            case .custom:
                customImage
            }
            let fallback = switch choice {
            case .standard:
                "app.fill"

            case .custom:
                "questionmark.app.dashed"
            }

            return Group {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: fallback)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 60, height: 60)
        }

        private var titleKey: String {
            switch choice {
            case .standard:
                "settings.appIcon.standard"

            case .custom:
                "settings.appIcon.custom"
            }
        }
    }

    private func iconSourceImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
#endif
