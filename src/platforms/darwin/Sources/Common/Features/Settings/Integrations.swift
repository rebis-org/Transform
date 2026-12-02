public import Backend
public import SwiftUI
import Design
import Macros
import Operations
import Shared
import Substrate

@MemberwiseInit(access: "package")
package struct ArchivesSettingsPane: View {
    @Bindable private var model: SettingsModel

    // periphery:ignore
    @State private var isFormatsExpanded: Bool = false

    package var body: some View {
        SettingsPaneView {
            Form {
                Section {
                    SettingsToggleRow(ArchivesSections.securityInheritQuarantine, isOn: $model.settings.inheritsQuarantine, forcedKey: SecurityPreferences.Key.inheritsQuarantineName, domain: .shared)
                } header: {
                    SettingsSectionHeader(ArchivesSections.security)
                }

                Section {
                    Toggle(#localized(ArchivesSections.planningEnabled.key), isOn: $model.settings.extractionResourceLimitEnabled)
                        .settingsRow(ArchivesSections.planningEnabled)
                    if ArchivesSections.planningValue.isAvailable(in: model.settings) {
                        SettingsByteCountRow(#localized(ArchivesSections.planningValue.key), bytes: $model.settings.extractionResourceLimit, isForced: model.settings.isForced(AppSettingsModel.Key.extractionResourceLimitName, in: .standard))
                            .settingsRow(ArchivesSections.planningValue)
                    }
                } header: {
                    SettingsSectionHeader(ArchivesSections.planning)
                } footer: {
                    Text(#localized("settings.resourceLimit.footnote"))
                }

                Section {
                    #if canImport(AppKit)

                        SettingsToggleRow(ArchivesSections.afterExtractionTrash, isOn: $model.settings.extraction.movesArchiveToTrashAfterExtraction, forcedKey: ExtractionPreferences.Key.movesArchiveToTrashAfterExtractionName)
                    #endif

                    Picker(#localized(ArchivesSections.afterExtractionOpen.key), selection: $model.settings.extraction.openAfterExtractionBehavior) {
                        Text(#localized("settings.doNothing")).tag(OpenAfterExtractionBehavior.doNothing)
                        #if canImport(AppKit)
                            Text(#localized("settings.revealFinder")).tag(OpenAfterExtractionBehavior.reveal)
                        #endif
                        Text(#localized("settings.openDefaultApp")).tag(OpenAfterExtractionBehavior.open)
                    }
                    .disabledIfForced(ExtractionPreferences.Key.openAfterExtractionBehaviorName, in: .standard)
                    .settingsRow(ArchivesSections.afterExtractionOpen)

                    if ArchivesSections.afterExtractionDelay.isAvailable(in: model.settings) {
                        StepperValueRow(
                            #localized(ArchivesSections.afterExtractionDelay.key),
                            value: $model.settings.extraction.openAfterExtractionDelay,
                            in: 0 ... 30,
                            step: Double(StepperStep.duration(in: 0 ... 30)),
                        ) { seconds in
                            Text(Formatting.durationSeconds(seconds))
                        }
                        .disabledIfForced(ExtractionPreferences.Key.openAfterExtractionDelayName, in: .standard)
                        .settingsRow(ArchivesSections.afterExtractionDelay)
                    }
                } header: {
                    SettingsSectionHeader(ArchivesSections.afterExtraction)
                }

                Section {
                    Picker(#localized(ArchivesSections.workingDirectoryTemporary.key), selection: $model.settings.extraction.temporaryDirectoryPolicy) {
                        Text(#localized("settings.window.tabbing.systemDefault")).tag(Temporary.Directory.systemDefault)
                        Text(#localized("common.applicationSupport")).tag(Temporary.Directory.applicationSupport)
                    }
                    .disabledIfForced(ExtractionPreferences.Key.temporaryDirectoryPolicyName, in: .standard)
                    .settingsRow(ArchivesSections.workingDirectoryTemporary)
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

    static let securityInheritQuarantine = SettingsRow(
        "common.inheritQuarantineAttribute",
        id: "settings.archives.security.inheritQuarantine",
    )

    static let security = SettingsSection(
        pane: .archives,
        key: "settings.security",
        rows: [securityInheritQuarantine],
        keywords: ["quarantine", "inherit"],
        keyNames: { AppSettingsModel.securityKeyNames },
        domain: .shared,
    )

    static let planningEnabled = SettingsRow(
        "settings.resourceLimit.enabled",
        id: "settings.archives.resourceLimit.enabled",
    )

    static let planningValue = SettingsRow(
        "settings.resourceLimit",
        id: "settings.archives.resourceLimit.value",
    ) { $0.extractionResourceLimitEnabled }

    static let planning = SettingsSection(
        pane: .archives,
        key: "settings.planning",
        rows: [planningEnabled, planningValue],
        keywords: ["resource", "limit", "bound"],
        keyNames: { AppSettingsModel.planningKeyNames },
        domain: .standard,
    )

    static let afterExtractionOpen = SettingsRow(
        "settings.openUnarchivedItems",
        id: "settings.archives.afterExtraction.openBehavior",
    )

    static let afterExtractionDelay = SettingsRow(
        "settings.delayOpening",
        id: "settings.archives.afterExtraction.openDelay",
    ) { $0.extraction.openAfterExtractionBehavior != .doNothing }

    #if canImport(AppKit)
        static let afterExtractionTrash = SettingsRow(
            "settings.moveArchiveTrashUnarchiving",
            id: "settings.archives.afterExtraction.moveToTrash",
        )
    #endif

    static let afterExtraction: SettingsSection = {
        var rows = [afterExtractionOpen, afterExtractionDelay]
        #if canImport(AppKit)
            rows.insert(afterExtractionTrash, at: 0)
        #endif
        return SettingsSection(
            pane: .archives,
            key: "settings.afterUnarchiving",
            rows: rows,
            keywords: ["trash", "open", "reveal", "delay", "unarchive"],
            keyNames: ExtractionPreferences.Key.afterExtractionKeyNames,
        )
    }()

    static let workingDirectoryTemporary = SettingsRow(
        "settings.temporaryDirectory",
        id: "settings.archives.workingDirectory.temporaryDirectory",
    )

    static let workingDirectory = SettingsSection(
        pane: .archives,
        key: "settings.workingDirectory",
        rows: [workingDirectoryTemporary],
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

#if canImport(AppKit)
    public import Backend
    public import SwiftUI
    import Design
    import Foundation
    import Macros
    import Shared
    import Substrate

    @MemberwiseInit
    struct ExtensionsSettingsPane: View {
        @Bindable private var model: SettingsModel

        var body: some View {
            SettingsPaneView {
                Form {
                    Section {
                        Picker(#localized(ExtensionsSections.quickLookViewMode.key), selection: $model.settings.lookExtension.viewMode) {
                            Text(#localized("settings.hierarchy")).tag(LookExtensionViewMode.hierarchy)
                            Text(#localized("settings.flatList")).tag(LookExtensionViewMode.flat)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.viewModeName)
                        .settingsRow(ExtensionsSections.quickLookViewMode)

                        Picker(#localized(ExtensionsSections.quickLookSortKey.key), selection: $model.settings.lookExtension.sortKey) {
                            Text(#localized("common.name")).tag(Sort.Key.name)
                            Text(#localized("common.size")).tag(Sort.Key.size)
                            Text(#localized("settings.date")).tag(Sort.Key.date)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.sortKeyName)
                        .settingsRow(ExtensionsSections.quickLookSortKey)

                        Picker(#localized(ExtensionsSections.quickLookSortDirection.key), selection: $model.settings.lookExtension.sortAscending) {
                            Text(#localized("settings.sortAscending")).tag(true)
                            Text(#localized("settings.sortDescending")).tag(false)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.sortAscendingName)
                        .settingsRow(ExtensionsSections.quickLookSortDirection)

                        Picker(#localized(ExtensionsSections.quickLookTimestampPrecision.key), selection: $model.settings.lookExtension.timestampPrecision) {
                            Text(#localized("settings.hidden")).tag(TimestampPrecision.hidden)
                            Text(#localized("settings.seconds")).tag(TimestampPrecision.seconds)
                            Text(#localized("settings.milliseconds")).tag(TimestampPrecision.milliseconds)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.timestampPrecisionName)
                        .settingsRow(ExtensionsSections.quickLookTimestampPrecision)

                        SettingsToggleRow(ExtensionsSections.quickLookSystemTimestamp, isOn: $model.settings.lookExtension.usesSystemTimestampFormat, forcedKey: LookExtensionPreferences.Key.usesSystemTimestampFormatName)

                        SettingsToggleRow(ExtensionsSections.quickLookUnarchiveButton, isOn: $model.settings.lookExtension.showsUnarchiveButton, forcedKey: LookExtensionPreferences.Key.showsUnarchiveButtonName)

                        SettingsToggleRow(ExtensionsSections.quickLookUnarchiveSelected, isOn: $model.settings.lookExtension.showsUnarchiveSelectedButton, forcedKey: LookExtensionPreferences.Key.showsUnarchiveSelectedButtonName)

                        SettingsToggleRow(ExtensionsSections.quickLookHiddenFiles, isOn: $model.settings.lookExtension.showsHiddenFiles, forcedKey: LookExtensionPreferences.Key.showsHiddenFilesName)

                        if model.settings.showsAllSettings {
                            StepperValueRow(#localized(ExtensionsSections.quickLookExpansionDepth.key), value: $model.settings.lookExtension.expansionDepth, in: 0 ... LookExtensionPreferences.maximumExpansionDepth, step: StepperStep.count(
                                in: 0 ... LookExtensionPreferences.maximumExpansionDepth,
                            )) { depth in
                                Text(verbatim: Formatting.quantity(depth, #localized("settings.unit.levels")))
                            }
                            .disabledIfForced(LookExtensionPreferences.Key.expansionDepthName)
                            .settingsRow(ExtensionsSections.quickLookExpansionDepth)

                            SettingsToggleRow(ExtensionsSections.quickLookNestedArchives, isOn: $model.settings.lookExtension.allowsNestedArchiveDrillDown, forcedKey: LookExtensionPreferences.Key.allowsNestedArchiveDrillDownName)

                            SettingsByteCountRow(#localized(ExtensionsSections.quickLookMaximumArchiveSize.key), bytes: $model.settings.lookExtension.maxPreviewArchiveSize, isForced: model.settings.isForced(LookExtensionPreferences.Key.maxPreviewArchiveSizeName))
                                .settingsRow(ExtensionsSections.quickLookMaximumArchiveSize)

                            SettingsNumberRow(#localized(ExtensionsSections.quickLookLoadTimeout.key), value: $model.settings.lookExtension.previewLoadTimeoutSeconds, format: .number, meaning: model.settings.lookExtension.previewLoadTimeoutSeconds > 0
                                ? Text(Formatting.durationSeconds(
                                    model.settings.lookExtension.previewLoadTimeoutSeconds,
                                ))
                                : nil, isForced: model.settings.isForced(LookExtensionPreferences.Key.previewLoadTimeoutSecondsName))
                                .settingsRow(ExtensionsSections.quickLookLoadTimeout)

                            ValueRow(Text(#localized(ExtensionsSections.quickLookDrillDownFormats.key))) {
                                DrillDownFormatsMenu(
                                    formats: $model.settings.lookExtension.drillDownFormats,
                                )
                            }
                            .disabledIfForced(LookExtensionPreferences.Key.drillDownFormatsName)
                            .settingsRow(ExtensionsSections.quickLookDrillDownFormats)
                        }
                        ActionRow(note: #localized("settings.quickLook.independentSettings")) {
                            Button(#localized("settings.quickLook.matchMainInterface")) {
                                let target = QuickLookMainInterfaceSettings(browser: model.settings.browserExtension.value)
                                model.settings.lookExtension.viewMode = target.viewMode
                                model.settings.lookExtension.sortKey = target.sortKey
                                model.settings.lookExtension.sortAscending = target.sortAscending
                            }
                            .disabled(QuickLookMainInterfaceSettings(browser: model.settings.browserExtension.value) == QuickLookMainInterfaceSettings(model.settings.lookExtension.value))
                            .accessibilityIdentifier("settings.extensions.quickLook.matchMainInterface")
                        }
                    } header: {
                        SettingsSectionHeader(ExtensionsSections.quickLook)
                    } footer: {
                        Text(#localized("settings.previewSize0MeansLimitTimeout"))
                    }
                    Section {
                        SettingsToggleRow(ExtensionsSections.finderOpenItem, isOn: $model.settings.finderExtension.showsOpenItem, forcedKey: FinderExtensionPreferences.Key.showsOpenItemName)

                        Picker(#localized(ExtensionsSections.finderArchiveNameFormat.key), selection: $model.settings.finderExtension.archiveNameFormat) {
                            Text(#localized("settings.nameFormatSource")).tag(ArchiveNameFormat.source)
                            Text(#localized("settings.nameFormatSourceDated")).tag(ArchiveNameFormat.sourceDated)
                        }
                        .disabledIfForced(FinderExtensionPreferences.Key.archiveNameFormatName)
                        .settingsRow(ExtensionsSections.finderArchiveNameFormat)

                        ForEach(
                            Array(model.settings.finderExtension.monitoredDirectories.enumerated()),
                            id: \.offset,
                        ) { index, directory in
                            ValueRow(
                                label: {
                                    TextField(
                                        #localized("common.path"),
                                        text: pathBinding(index: index, directory: directory),
                                    )
                                    .multilineTextAlignment(.trailing)
                                    .accessibilityIdentifier("settings.extensions.finder.directory.\(index).path")
                                },
                                trailing: {
                                    Button {
                                        guard let index = directoryIndex(index, matching: directory) else { return }

                                        model.settings.finderExtension.removeMonitoredDirectory(at: index)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(#localized("settings.shortcuts.remove"))
                                    .accessibilityIdentifier("settings.extensions.finder.directory.\(index).remove")
                                },
                            )
                        }

                        ActionRow(note: #localized("settings.emptyListMonitorsHomeDirectory")) {
                            Button(#localized("settings.addDirectory")) {
                                model.settings.finderExtension.monitoredDirectories.append("")
                            }
                            .accessibilityIdentifier("settings.extensions.finder.directory.add")
                        }
                    } header: {
                        SettingsSectionHeader(ExtensionsSections.finder)
                    }
                    Section {
                        ForEach(ActionMenu.rows, id: \.message) { item in
                            let row = ExtensionsSections.commandRow(item)
                            let title = #localized(row.key)
                            Toggle(#localized("settings.showCommand", title), isOn: showsBinding(item))
                                .disabledIfForced(FinderExtensionPreferences.Key.hiddenCommandsName, in: .standard)
                                .settingsRow(row)
                        }
                    } header: {
                        SettingsSectionHeader(ExtensionsSections.commands)
                    } footer: {
                        Text(#localized("settings.commandsFooter"))
                    }
                }
                .groupedForm()
            }
        }

        private func directoryIndex(_ index: Int, matching directory: String) -> Int? {
            let directories = model.settings.finderExtension.monitoredDirectories
            guard directories.indices.contains(index), directories[index] == directory else { return nil }

            return index
        }

        private func pathBinding(index: Int, directory: String) -> Binding<String> {
            Binding(
                get: {
                    guard let index = directoryIndex(index, matching: directory) else { return "" }

                    return model.settings.finderExtension.monitoredDirectories[index]
                },
                set: { newValue in
                    guard let index = directoryIndex(index, matching: directory) else { return }

                    model.settings.finderExtension.monitoredDirectories[index] = newValue
                },
            )
        }

        private func showsBinding(_ row: ActionMenuRow) -> Binding<Bool> {
            Binding(
                get: { model.settings.finderExtension.shows(row) },
                set: { model.settings.finderExtension.setShows($0, for: row) },
            )
        }
    }

    enum ExtensionsSections {
        static let quickLookViewMode = SettingsRow(
            "common.viewMode",
            id: "settings.extensions.quickLook.viewMode",
        )
        static let quickLookSortKey = SettingsRow(
            "settings.browser.sortKey",
            id: "settings.extensions.quickLook.sortKey",
        )
        static let quickLookSortDirection = SettingsRow(
            "settings.sortDirection",
            id: "settings.extensions.quickLook.sortAscending",
        )
        static let quickLookTimestampPrecision = SettingsRow(
            "settings.timestampPrecision",
            id: "settings.extensions.quickLook.timestampPrecision",
        )
        static let quickLookSystemTimestamp = SettingsRow(
            "settings.useSystemTimestampFormat",
            id: "settings.extensions.quickLook.systemTimestampFormat",
        )
        static let quickLookUnarchiveButton = SettingsRow(
            "settings.showUnarchiveButtonBar",
            id: "settings.extensions.quickLook.unarchiveButtonBar",
        )
        static let quickLookUnarchiveSelected = SettingsRow(
            "settings.showUnarchiveSelectedButton",
            id: "settings.extensions.quickLook.unarchiveSelectedButton",
        )
        static let quickLookHiddenFiles = SettingsRow(
            "settings.browser.showHidden",
            id: "settings.extensions.quickLook.hiddenFiles",
        )

        static let quickLookExpansionDepth = SettingsRow(
            "settings.defaultExpansionDepth",
            id: "settings.extensions.quickLook.expansionDepth",
            scope: .standard,
        )
        static let quickLookNestedArchives = SettingsRow(
            "settings.browseNestedArchives",
            id: "settings.extensions.quickLook.nestedArchives",
            scope: .standard,
        )
        static let quickLookMaximumArchiveSize = SettingsRow(
            "settings.maximumPreviewArchiveSize",
            id: "settings.extensions.quickLook.maximumArchiveSize",
            scope: .standard,
        )
        static let quickLookLoadTimeout = SettingsRow(
            "settings.previewLoadTimeout",
            id: "settings.extensions.quickLook.loadTimeout",
            scope: .standard,
        )
        static let quickLookDrillDownFormats = SettingsRow(
            "settings.drillDownFormats",
            id: "settings.extensions.quickLook.drillDownFormats",
            scope: .standard,
        )

        static let quickLook = SettingsSection(
            pane: .extensions,
            key: "settings.quickLook",
            rows: [
                quickLookViewMode,
                quickLookSortKey,
                quickLookSortDirection,
                quickLookTimestampPrecision,
                quickLookSystemTimestamp,
                quickLookUnarchiveButton,
                quickLookUnarchiveSelected,
                quickLookHiddenFiles,
                quickLookExpansionDepth,
                quickLookNestedArchives,
                quickLookMaximumArchiveSize,
                quickLookLoadTimeout,
                quickLookDrillDownFormats,
            ],
            keywords: ["preview", "unarchive", "selected", "expansion", "drill"],
            keyNames: LookExtensionPreferences.Key.observedKeyNames,
            domain: .shared,
        )

        static let finderOpenItem = SettingsRow(
            "settings.showOpenCommand",
            id: "settings.extensions.finder.openItem",
        )
        static let finderArchiveNameFormat = SettingsRow(
            "settings.archiveNameFormat",
            id: "settings.extensions.finder.archiveNameFormat",
        )

        static let finder = SettingsSection(
            pane: .extensions,
            key: "settings.finder",
            rows: [finderOpenItem, finderArchiveNameFormat],
            terms: ["settings.addDirectory"],
            keywords: ["menu", "monitored", "directories", "name", "date"],
            keyNames: FinderExtensionPreferences.Key.finderKeyNames,
            domain: .shared,
        )

        static func commandRow(_ row: ActionMenuRow) -> SettingsRow {
            SettingsRow(
                row.titleKey,
                id: "settings.extensions.finder.command.\(row.message)",
            )
        }

        static let commands = SettingsSection(
            pane: .extensions,
            key: "settings.commands",
            rows: ActionMenu.rows.map(commandRow),
            keywords: ["menu", "commands", "services", "compress", "archive", "decompress", "unarchive"],
            keyNames: FinderExtensionPreferences.Key.commandsKeyNames,
            domain: .shared,
        )

        static let all: [SettingsSection] = [
            quickLook,
            finder,
            commands,
        ]
    }

    private struct QuickLookMainInterfaceSettings: Equatable {
        var viewMode: LookExtensionViewMode
        var sortKey: Sort.Key
        var sortAscending: Bool

        init(browser: BrowserPreferences) {
            viewMode = browser.defaultViewMode == .icon ? .hierarchy : .flat
            sortKey = browser.defaultSortKey
            sortAscending = browser.defaultSortAscending
        }

        init(_ look: LookExtensionPreferences) {
            viewMode = look.viewMode
            sortKey = look.sortKey
            sortAscending = look.sortAscending
        }
    }

    private struct DrillDownFormatsMenu: View {
        @Binding var formats: [String]

        private let candidates = Format.allCases.filter(\.isContainer)

        var body: some View {
            Menu {
                ForEach(candidates, id: \.rawValue) { format in
                    let name = format.rawValue.lowercased()
                    Button {
                        var selected = Set(formats)
                        if selected.contains(name) {
                            selected.remove(name)
                        } else {
                            selected.insert(name)
                        }
                        formats = candidates
                            .map { $0.rawValue.lowercased() }
                            .filter { selected.contains($0) }
                    } label: {
                        Label(
                            format.preferredExtension,
                            systemImage: formats.contains(name) ? "checkmark" : "",
                        )
                    }
                }
            } label: {
                Text(summary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(#localized("settings.drillDownFormats"))
        }

        private var summary: String {
            let names = candidates
                .filter { formats.contains($0.rawValue.lowercased()) }
                .map(\.preferredExtension)
            guard !names.isEmpty else {
                return #localized("common.none")
            }

            return names.joined(separator: ", ")
        }
    }
#endif

extension EnvironmentValues {
    @Entry public var licensesPane: AnyView?
    @Entry public var changelogPane: AnyView?
    @Entry public var paidPane: AnyView?
    @Entry public var onShowPaidPane: PaidPaneAction?
    @Entry public var hasPaidAccess = false
}

@MemberwiseInit
@MemberwiseEquatable
public struct PaidPaneAction: Equatable {
    @EqualityExcluded private let action: () -> Void

    public func callAsFunction() { action() }
}

private struct HostedPane: View {
    let content: AnyView?

    var body: some View {
        content ?? AnyView(EmptyView())
    }
}

package struct SettingsPaidPane: View {
    @Environment(\.paidPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}

package struct SettingsLicensesPane: View {
    @Environment(\.licensesPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}

package struct SettingsChangelogPane: View {
    @Environment(\.changelogPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}
