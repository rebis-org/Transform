package import SwiftUI
import Backend
import Design
import Macros
import Operations
import Shared
import Substrate

@MemberwiseInit(access: "package")
package struct ArchivesSettingsPane: View {
    @Bindable private var model: SettingsModel

    @State private var isFormatsExpanded: Bool = false

    package var body: some View {
        SettingsPaneView {
            Form {
                Section {
                    SettingsToggleRow(titleKey: "common.inheritQuarantineAttribute", isOn: $model.settings.inheritsQuarantine, forcedKey: SecurityPreferences.Key.inheritsQuarantineName, domain: .shared, identifier: "settings.archives.security.inheritQuarantine")
                } header: {
                    SettingsSectionHeader(ArchivesSections.security)
                }

                Section {
                    Toggle(#localized("settings.resourceLimit.enabled"), isOn: $model.settings.extractionResourceLimitEnabled)
                        .accessibilityIdentifier("settings.archives.resourceLimit.enabled")
                    if model.settings.extractionResourceLimitEnabled {
                        SettingsByteCountRow(#localized("settings.resourceLimit"), bytes: $model.settings.extractionResourceLimit, isForced: model.settings.isForced(AppSettingsModel.Key.extractionResourceLimitName, in: .standard))
                            .accessibilityIdentifier("settings.archives.resourceLimit.value")
                    }
                } header: {
                    SettingsSectionHeader(ArchivesSections.planning)
                } footer: {
                    Text(#localized("settings.resourceLimit.footnote"))
                }

                Section {
                    #if canImport(AppKit)

                        SettingsToggleRow(titleKey: "settings.moveArchiveTrashUnarchiving", isOn: $model.settings.extraction.movesArchiveToTrashAfterExtraction, forcedKey: ExtractionPreferences.Key.movesArchiveToTrashAfterExtractionName, domain: .standard, identifier: "settings.archives.afterExtraction.moveToTrash")
                    #endif

                    Picker(#localized("settings.openUnarchivedItems"), selection: $model.settings.extraction.openAfterExtractionBehavior) {
                        Text(#localized("settings.doNothing")).tag(OpenAfterExtractionBehavior.doNothing)
                        #if canImport(AppKit)
                            Text(#localized("settings.revealFinder")).tag(OpenAfterExtractionBehavior.reveal)
                        #endif
                        Text(#localized("settings.openDefaultApp")).tag(OpenAfterExtractionBehavior.open)
                    }
                    .disabledIfForced(ExtractionPreferences.Key.openAfterExtractionBehaviorName, in: .standard)
                    .accessibilityIdentifier("settings.archives.afterExtraction.openBehavior")

                    if model.settings.extraction.openAfterExtractionBehavior != .doNothing {
                        StepperValueRow(
                            #localized("settings.delayOpening"),
                            value: $model.settings.extraction.openAfterExtractionDelay,
                            in: 0 ... 30,
                            step: Double(StepperStep.duration(in: 0 ... 30)),
                        ) { seconds in
                            Text(Formatting.durationSeconds(seconds))
                        }
                        .disabledIfForced(ExtractionPreferences.Key.openAfterExtractionDelayName, in: .standard)
                        .accessibilityIdentifier("settings.archives.afterExtraction.openDelay")
                    }
                } header: {
                    SettingsSectionHeader(ArchivesSections.afterExtraction)
                }

                Section {
                    Picker(#localized("settings.temporaryDirectory"), selection: $model.settings.extraction.temporaryDirectoryPolicy) {
                        Text(#localized("settings.window.tabbing.systemDefault")).tag(Temporary.Directory.systemDefault)
                        Text(#localized("common.applicationSupport")).tag(Temporary.Directory.applicationSupport)
                    }
                    .disabledIfForced(ExtractionPreferences.Key.temporaryDirectoryPolicyName, in: .standard)
                    .accessibilityIdentifier("settings.archives.workingDirectory.temporaryDirectory")
                } header: {
                    SettingsSectionHeader(ArchivesSections.workingDirectory)
                }

                Section(isExpanded: $isFormatsExpanded) {
                    SupportedFormatsRows(capabilities: model.capabilities)
                } header: {
                    SettingsSectionHeader(ArchivesSections.supportedFormats)
                }
            }
            .groupedForm()
        }
    }
}

enum ArchivesSections {
    static let supportedFormats = SettingsSection(
        pane: .archives,
        key: "settings.supportedFormats",
        keywords: ["format", "support", "codec", "container"],
    )

    static let security = SettingsSection(
        pane: .archives,
        key: "settings.security",
        optionKeys: ["common.inheritQuarantineAttribute"],
        keywords: ["quarantine", "inherit"],
        keyNames: { AppSettingsModel.securityKeyNames },
        domain: .shared,
    )

    static let planning = SettingsSection(
        pane: .archives,
        key: "settings.planning",
        optionKeys: ["settings.resourceLimit"],
        keywords: ["resource", "limit", "bound"],
        keyNames: { AppSettingsModel.planningKeyNames },
        domain: .standard,
    )

    static let afterExtraction = SettingsSection(
        pane: .archives,
        key: "settings.afterUnarchiving",
        optionKeys: [
            "settings.moveArchiveTrashUnarchiving",
            "settings.openUnarchivedItems",
            "settings.delayOpening",
        ],
        keywords: ["trash", "open", "reveal", "delay", "unarchive"],
        keyNames: ExtractionPreferences.Key.afterExtractionKeyNames,
    )

    static let workingDirectory = SettingsSection(
        pane: .archives,
        key: "settings.workingDirectory",
        optionKeys: ["settings.temporaryDirectory"],
        keywords: ["temporary", "directory", "application", "support"],
        keyNames: ExtractionPreferences.Key.workingDirectoryKeyNames,
    )

    static let all: [SettingsSection] = [
        security,
        planning,
        afterExtraction,
        workingDirectory,
        supportedFormats,
    ]
}
