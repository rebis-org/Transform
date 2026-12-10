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

        SettingsPaneView {
            Form {
                Section {
                    SettingsToggleRow(titleKey: "settings.scope.standard", isOn: $model.settings.showsAllSettings, forcedKey: AppSettingsModel.Key.showsAllSettingsName, domain: .standard, identifier: "settings.general.interfaceMode")
                } header: {
                    SettingsSectionHeader(GeneralSections.interfaceMode)
                } footer: {
                    Text(#localized("settings.interfaceModeFootnote"))
                }

                #if canImport(AppKit)
                    AppIconSettingsSection()
                #endif

                #if canImport(AppKit)
                    WindowSettingsSection(model: model)

                    Section {
                        SettingsToggleRow(titleKey: "settings.revealResultsFinderCompletion", isOn: $model.settings.revealInFinderAfterCompletion, forcedKey: AppSettingsModel.Key.revealInFinderAfterCompletionName, domain: .standard, identifier: "settings.general.revealResults")

                        SettingsToggleRow(
                            titleKey: "settings.rememberRecentlyOpenedArchives",
                            isOn: Binding(
                                get: { model.settings.rememberRecentArchives },
                                set: { model.setRememberRecentArchives($0) },
                            ),
                            forcedKey: AppSettingsModel.Key.rememberRecentArchivesName,
                            domain: .standard,
                            identifier: "settings.general.rememberRecentArchives",
                        )
                    } header: {
                        SettingsSectionHeader(GeneralSections.behavior)
                    }
                #else
                    Section {
                        SettingsToggleRow(titleKey: "settings.rememberRecentlyOpenedArchives", isOn: $model.settings.rememberRecentArchives, forcedKey: AppSettingsModel.Key.rememberRecentArchivesName, domain: .standard, identifier: "settings.general.rememberRecentArchives")
                    } header: {
                        SettingsSectionHeader(GeneralSections.behavior)
                    }
                #endif

                #if canImport(UIKit)
                    FabSettingsSection(model: model)
                #endif

                if model.settings.showsAllSettings {
                    SearchIndexSettingsSection(model: model)
                    SearchRelevanceSettingsSection(model: model)
                }

                Section {
                    Picker(#localized("settings.language.applicationLanguage"), selection: Binding(
                        get: { appLanguage },
                        set: { model.setAppLanguage($0) },
                    )) {
                        ForEach(Language.allCases, id: \.self) { language in
                            Text(language.displayName(locale: Language.uiLocale))
                                .tag(language)
                        }
                    }
                    .disabledIfForced(AppSettingsModel.Key.appLanguageName, in: .standard)
                    .accessibilityIdentifier("settings.general.language")
                } header: {
                    SettingsSectionHeader(GeneralSections.language)
                } footer: {
                    Text(#localized("settings.language.restartRequired"))
                }

                Section {
                    SettingsToggleRow(titleKey: "icloud.sync", isOn: $model.settings.cloudSyncPolicy.isEnabled, forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, identifier: "settings.general.icloud.sync")

                    SettingsToggleRow(titleKey: "icloud.group.language", isOn: cloudGroupBinding(.language), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, isDisabled: !cloudSyncPolicy.isEnabled, identifier: "settings.general.icloud.language")

                    SettingsToggleRow(titleKey: "icloud.group.shortcuts", isOn: cloudGroupBinding(.shortcuts), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, isDisabled: !cloudSyncPolicy.isEnabled, identifier: "settings.general.icloud.shortcuts")

                    SettingsToggleRow(titleKey: "icloud.group.fab", isOn: cloudGroupBinding(.fab), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, isDisabled: !cloudSyncPolicy.isEnabled, identifier: "settings.general.icloud.fab")

                    SettingsToggleRow(titleKey: "icloud.group.presets", isOn: cloudGroupBinding(.presets), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, isDisabled: !cloudSyncPolicy.isEnabled, identifier: "settings.general.icloud.presets")

                    SettingsToggleRow(titleKey: "icloud.group.exclusions", isOn: cloudGroupBinding(.exclusions), forcedKey: AppSettingsModel.Key.cloudSyncPolicyName, domain: .standard, isDisabled: !cloudSyncPolicy.isEnabled, identifier: "settings.general.icloud.exclusions")
                } header: {
                    SettingsSectionHeader(GeneralSections.icloud)
                } footer: {
                    Text(#localized("icloud.sync.footnote"))
                }

                Section {
                    SettingsToggleRow(titleKey: "settings.automaticallyCleanUpTemporaryFiles", isOn: $model.settings.cache.automaticCleanupEnabled, forcedKey: CachePreferences.Key.automaticCleanupEnabledName, domain: .standard, identifier: "settings.general.cache.automaticCleanup")

                    if model.settings.cache.automaticCleanupEnabled {
                        StepperValueRow(#localized("settings.deleteFilesOlderThan"), value: $model.settings.cache.maxAgeDays, in: 1 ... 365, step: StepperStep.duration(in: 1 ... 365)) { days in
                            Text(verbatim: Formatting.quantity(days, #localized("settings.unit.days")))
                        }
                        .disabledIfForced(CachePreferences.Key.maxAgeDaysName, in: .standard)
                        .accessibilityIdentifier("settings.general.cache.maxAgeDays")
                    }
                } header: {
                    SettingsSectionHeader(GeneralSections.cache)
                }

                Section {
                    SettingsToggleRow(
                        titleKey: "settings.taskCompletionNotifications",
                        isOn: Binding(
                            get: { sendNotifications },
                            set: { model.setCompletionNotifications($0) },
                        ),
                        forcedKey: NotificationPreferences.Key.sendCompletionNotificationsName,
                        domain: .standard,
                        identifier: "settings.general.notifications.enabled",
                    )
                    SettingsToggleRow(titleKey: "settings.completionFeedback", isOn: $model.settings.tasks.showsCompletionFeedback, forcedKey: TaskLifecyclePreferences.Key.showsCompletionFeedbackName, domain: .standard, identifier: "settings.general.completionFeedback")
                    ValueRow(#localized("settings.diagnostics.notificationPermission")) {
                        HStack(spacing: Dimensions.Layout.base) {
                            Text(#localized(notificationStatusKey(notificationStatus)))
                                .foregroundStyle(notificationStatusColor(notificationStatus))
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
                    SettingsToggleRow(titleKey: "settings.showProgressHud", isOn: $model.settings.progress.showsHUD, forcedKey: TaskProgressPreferences.Key.showsHUDName, domain: .standard, identifier: "settings.general.progress.hud")

                    SettingsToggleRow(titleKey: "settings.showThroughputChart", isOn: $model.settings.progress.showsThroughputChart, forcedKey: TaskProgressPreferences.Key.showsThroughputChartName, domain: .standard, identifier: "settings.general.progress.throughputChart")

                    if model.settings.showsAllSettings, model.settings.progress.showsThroughputChart {
                        StepperValueRow(#localized("settings.chartSamples"), value: $model.settings.progress.sampleCount, in: TaskProgressPreferences.sampleCountRange, step: StepperStep.count(
                            in: TaskProgressPreferences.sampleCountRange,
                        ))
                        .disabledIfForced(TaskProgressPreferences.Key.sampleCountName, in: .standard)
                        .accessibilityIdentifier("settings.general.progress.chartSamples")
                    }
                } header: {
                    SettingsSectionHeader(GeneralSections.progress)
                }

                Section {
                    Picker(#localized("settings.cancelingPausedTask"), selection: $model.settings.tasks.suspendedCancelConfirmation) {
                        Text(#localized("settings.askRunning")).tag(SuspendedTaskCancelConfirmation.followRunning)
                        Text(#localized("settings.cancelImmediately")).tag(SuspendedTaskCancelConfirmation.immediate)
                    }
                    .disabledIfForced(TaskLifecyclePreferences.Key.suspendedCancelConfirmationName, in: .standard)
                    .accessibilityIdentifier("settings.general.tasks.cancelSuspended")

                    Picker(#localized("settings.reopeningUnfinishedTasks"), selection: $model.settings.tasks.suspendedRecovery) {
                        Text(#localized("settings.waitMeResumeThem")).tag(SuspendedTaskRecovery.waitForClaim)
                        Text(#localized("settings.resumeThemAutomatically")).tag(SuspendedTaskRecovery.autoResume)
                    }
                    .disabledIfForced(TaskLifecyclePreferences.Key.suspendedRecoveryName, in: .standard)
                    .accessibilityIdentifier("settings.general.tasks.recovery")

                    Picker(#localized("settings.savedTaskPasswords"), selection: keychainAccessibilityBinding) {
                        Text(#localized("settings.accessibleFirstUnlock")).tag(KeychainAccessibility.afterFirstUnlock)
                        Text(#localized("settings.unlockedDevice")).tag(KeychainAccessibility.whenUnlockedThisDeviceOnly)
                    }
                    .accessibilityIdentifier("settings.general.tasks.keychainAccessibility")
                } header: {
                    SettingsSectionHeader(GeneralSections.tasks)
                }

                #if canImport(UIKit)
                    Section {
                        SettingsToggleRow(titleKey: "settings.privacyOverlay", isOn: $model.settings.security.showsPrivacyOverlay, forcedKey: SecurityPreferences.Key.showsPrivacyOverlayName, domain: .shared, identifier: "settings.general.security.privacyOverlay")
                    } header: {
                        SettingsSectionHeader(GeneralSections.privacy)
                    }
                #endif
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

    private func notificationStatusKey(_ status: Authorization) -> String {
        switch status {
        case .notDetermined:
            "settings.diagnostics.permissionNotDetermined"

        case .denied:
            "settings.diagnostics.permissionDenied"

        default:
            "settings.diagnostics.permissionGranted"
        }
    }

    private func notificationStatusColor(_ status: Authorization) -> Color {
        switch status {
        case .notDetermined:
            .secondary

        case .denied:
            Palette.destructive

        default:
            Palette.success
        }
    }

    private var keychainAccessibilityBinding: Binding<KeychainAccessibility> {
        $model.settings.security.taskPasswords
    }
}

enum GeneralSections {
    static let interfaceMode = SettingsSection(
        pane: .general,
        key: "settings.interfaceMode",
        optionKeys: ["settings.scope.standard"],
        keywords: ["interface", "mode", "scope", "standard", "streamlined"],
        keyNames: AppSettingsModel.Key.scopeKeyNames,
    )

    static let behavior: SettingsSection = {
        var optionKeys = ["settings.rememberRecentlyOpenedArchives"]
        var keywords = ["recent", "archives"]
        #if canImport(AppKit)
            optionKeys.append("settings.revealResultsFinderCompletion")
            keywords += ["reveal", "finder"]
        #endif
        return SettingsSection(
            pane: .general,
            key: "settings.behavior",
            optionKeys: optionKeys,
            keywords: keywords,
            keyNames: { AppSettingsModel.behaviorKeyNames },
            domain: .standard,
        )
    }()

    static let language = SettingsSection(
        pane: .general,
        key: "settings.language.title",
        optionKeys: ["settings.language.applicationLanguage"],
        keywords: ["localization", "locale", "system"],
        keyNames: { AppSettingsModel.languageKeyNames + [AppSettingsModel.appleLanguagesKey] },
        domain: .standard,
    )

    static let icloud = SettingsSection(
        pane: .general,
        key: "icloud.sync",
        optionKeys: [
            "icloud.sync",
            "icloud.group.language",
            "icloud.group.shortcuts",
            "icloud.group.fab",
            "icloud.group.presets",
            "icloud.group.exclusions",
        ],
        keywords: ["icloud", "sync", "cloud", "device", "language", "shortcuts", "fab", "presets", "exclusions"],
        keyNames: AppSettingsModel.Key.cloudSyncKeyNames,
    )

    static let cache = SettingsSection(
        pane: .general,
        key: "settings.cache",
        optionKeys: [
            "settings.automaticallyCleanUpTemporaryFiles",
            "settings.deleteFilesOlderThan",
        ],
        keywords: ["cleanup", "temporary", "files", "age"],
        keyNames: CachePreferences.Key.observedKeyNames,
    )

    static let notifications = SettingsSection(
        pane: .general,
        key: "settings.notifications",
        optionKeys: [
            "settings.taskCompletionNotifications",
            "settings.completionFeedback",
            "settings.diagnostics.notificationPermission",
            "settings.diagnostics.requestPermission",
            "settings.diagnostics.openSystemSettings",
        ],
        keywords: ["notification", "completion", "banner", "permission", "feedback"],
        keyNames: NotificationPreferences.Key.observedKeyNames + [TaskLifecyclePreferences.Key.showsCompletionFeedbackName],
    )

    static let progress = SettingsSection(
        pane: .general,
        key: "settings.progress",
        optionKeys: [
            "settings.showProgressHud",
            "settings.showThroughputChart",
        ],
        standardOptionKeys: ["settings.chartSamples"],
        keywords: ["hud", "throughput", "chart", "samples"],
        keyNames: TaskProgressPreferences.Key.observedKeyNames,
    )

    static let tasks: SettingsSection = {
        var optionKeys = [
            "settings.cancelingPausedTask",
            "settings.reopeningUnfinishedTasks",
            "settings.savedTaskPasswords",
        ]
        var keywords: [String] = [
            "suspend", "resume", "cancel", "suspended", "recovery", "restart", "unfinished",
            "passwords", "keychain",
        ]
        #if canImport(UIKit)
            optionKeys.append("settings.privacyOverlay")
            keywords += ["privacy", "overlay"]
        #endif
        return SettingsSection(
            pane: .general,
            key: "settings.tasks",
            optionKeys: optionKeys,
            keywords: keywords,
            keyNames: TaskLifecyclePreferences.Key.observedKeyNames,
        )
    }()

    #if canImport(UIKit)

        static let privacy = SettingsSection(
            pane: .general,
            key: "settings.security",
            keyNames: SecurityPreferences.Key.privacyKeyNames,
            domain: .shared,
        )
    #endif

    static let all: [SettingsSection] = {
        var sections: [SettingsSection] = [interfaceMode]
        #if canImport(AppKit)
            sections.append(window)
            sections.append(appIcon)
        #endif
        sections.append(behavior)
        sections.append(searchIndex)
        sections.append(searchRelevance)
        #if canImport(UIKit)
            sections.append(fab)
            sections.append(privacy)
        #endif
        sections += [
            language,
            icloud,
            cache,
            notifications,
            progress,
            tasks,
        ]
        return sections
    }()
}
