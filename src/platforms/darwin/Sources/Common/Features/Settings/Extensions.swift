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
                        Picker(#localized("common.viewMode"), selection: $model.settings.lookExtension.viewMode) {
                            Text(#localized("settings.hierarchy")).tag(LookExtensionViewMode.hierarchy)
                            Text(#localized("settings.flatList")).tag(LookExtensionViewMode.flat)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.viewModeName)
                        .accessibilityIdentifier("settings.extensions.quickLook.viewMode")

                        Picker(#localized("settings.browser.sortKey"), selection: $model.settings.lookExtension.sortKey) {
                            Text(#localized("common.name")).tag(Sort.Key.name)
                            Text(#localized("common.size")).tag(Sort.Key.size)
                            Text(#localized("settings.date")).tag(Sort.Key.date)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.sortKeyName)
                        .accessibilityIdentifier("settings.extensions.quickLook.sortKey")

                        SettingsToggleRow(titleKey: "settings.sortAscending", isOn: $model.settings.lookExtension.sortAscending, forcedKey: LookExtensionPreferences.Key.sortAscendingName, identifier: "settings.extensions.quickLook.sortAscending")

                        Picker(#localized("settings.timestampPrecision"), selection: $model.settings.lookExtension.timestampPrecision) {
                            Text(#localized("settings.hidden")).tag(TimestampPrecision.hidden)
                            Text(#localized("settings.seconds")).tag(TimestampPrecision.seconds)
                            Text(#localized("settings.milliseconds")).tag(TimestampPrecision.milliseconds)
                        }
                        .disabledIfForced(LookExtensionPreferences.Key.timestampPrecisionName)
                        .accessibilityIdentifier("settings.extensions.quickLook.timestampPrecision")

                        SettingsToggleRow(titleKey: "settings.useSystemTimestampFormat", isOn: $model.settings.lookExtension.usesSystemTimestampFormat, forcedKey: LookExtensionPreferences.Key.usesSystemTimestampFormatName, identifier: "settings.extensions.quickLook.systemTimestampFormat")

                        SettingsToggleRow(titleKey: "settings.showUnarchiveButtonBar", isOn: $model.settings.lookExtension.showsUnarchiveButton, forcedKey: LookExtensionPreferences.Key.showsUnarchiveButtonName, identifier: "settings.extensions.quickLook.unarchiveButtonBar")

                        SettingsToggleRow(titleKey: "settings.showUnarchiveSelectedButton", isOn: $model.settings.lookExtension.showsUnarchiveSelectedButton, forcedKey: LookExtensionPreferences.Key.showsUnarchiveSelectedButtonName, identifier: "settings.extensions.quickLook.unarchiveSelectedButton")

                        SettingsToggleRow(titleKey: "settings.browser.showHidden", isOn: $model.settings.lookExtension.showsHiddenFiles, forcedKey: LookExtensionPreferences.Key.showsHiddenFilesName, identifier: "settings.extensions.quickLook.hiddenFiles")

                        if model.settings.showsAllSettings {
                            StepperValueRow(#localized("settings.defaultExpansionDepth"), value: $model.settings.lookExtension.expansionDepth, in: 0 ... LookExtensionPreferences.maximumExpansionDepth, step: StepperStep.count(
                                in: 0 ... LookExtensionPreferences.maximumExpansionDepth,
                            )) { depth in
                                Text(verbatim: Formatting.quantity(depth, #localized("settings.unit.levels")))
                            }
                            .disabledIfForced(LookExtensionPreferences.Key.expansionDepthName)
                            .accessibilityIdentifier("settings.extensions.quickLook.expansionDepth")

                            SettingsToggleRow(titleKey: "settings.browseNestedArchives", isOn: $model.settings.lookExtension.allowsNestedArchiveDrillDown, forcedKey: LookExtensionPreferences.Key.allowsNestedArchiveDrillDownName, identifier: "settings.extensions.quickLook.nestedArchives")

                            SettingsByteCountRow(#localized("settings.maximumPreviewArchiveSize"), bytes: $model.settings.lookExtension.maxPreviewArchiveSize, isForced: model.settings.isForced(LookExtensionPreferences.Key.maxPreviewArchiveSizeName))
                                .accessibilityIdentifier("settings.extensions.quickLook.maximumArchiveSize")

                            SettingsNumberRow(#localized("settings.previewLoadTimeout"), value: $model.settings.lookExtension.previewLoadTimeoutSeconds, format: .number, meaning: model.settings.lookExtension.previewLoadTimeoutSeconds > 0
                                ? Text(Formatting.durationSeconds(
                                    model.settings.lookExtension.previewLoadTimeoutSeconds,
                                ))
                                : nil, isForced: model.settings.isForced(LookExtensionPreferences.Key.previewLoadTimeoutSecondsName))
                                .accessibilityIdentifier("settings.extensions.quickLook.loadTimeout")

                            ValueRow(Text(#localized("settings.drillDownFormats"))) {
                                DrillDownFormatsMenu(
                                    formats: $model.settings.lookExtension.drillDownFormats,
                                )
                            }
                            .disabledIfForced(LookExtensionPreferences.Key.drillDownFormatsName)
                            .accessibilityIdentifier("settings.extensions.quickLook.drillDownFormats")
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
                        SettingsToggleRow(titleKey: "settings.showOpenCommand", isOn: $model.settings.finderExtension.showsOpenItem, forcedKey: FinderExtensionPreferences.Key.showsOpenItemName, identifier: "settings.extensions.finder.openItem")

                        Picker(#localized("settings.archiveNameFormat"), selection: $model.settings.finderExtension.archiveNameFormat) {
                            Text(#localized("settings.nameFormatSource")).tag(ArchiveNameFormat.source)
                            Text(#localized("settings.nameFormatSourceDated")).tag(ArchiveNameFormat.sourceDated)
                        }
                        .disabledIfForced(FinderExtensionPreferences.Key.archiveNameFormatName)
                        .accessibilityIdentifier("settings.extensions.finder.archiveNameFormat")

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
                        ForEach(ActionMenu.rows, id: \.message) { row in
                            Toggle(#localized("settings.showCommand", row.title), isOn: showsBinding(row))
                                .disabledIfForced(FinderExtensionPreferences.Key.hiddenCommandsName, in: .standard)
                                .accessibilityIdentifier("settings.extensions.finder.command.\(row.message)")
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
        static let quickLook = SettingsSection(
            pane: .extensions,
            key: "settings.quickLook",
            optionKeys: [
                "common.viewMode",
                "settings.browser.sortKey",
                "settings.sortAscending",
                "settings.timestampPrecision",
                "settings.useSystemTimestampFormat",
                "settings.showUnarchiveButtonBar",
                "settings.showUnarchiveSelectedButton",
                "settings.browser.showHidden",
            ],

            standardOptionKeys: [
                "settings.defaultExpansionDepth",
                "settings.browseNestedArchives",
                "settings.maximumPreviewArchiveSize",
                "settings.previewLoadTimeout",
                "settings.drillDownFormats",
            ],
            keywords: ["preview", "unarchive", "selected", "expansion", "drill"],
            keyNames: LookExtensionPreferences.Key.observedKeyNames,
            domain: .shared,
        )

        static let finder = SettingsSection(
            pane: .extensions,
            key: "settings.finder",
            optionKeys: [
                "settings.showOpenCommand",
                "settings.archiveNameFormat",
                "settings.addDirectory",
            ],
            keywords: ["menu", "monitored", "directories", "name", "date"],
            keyNames: FinderExtensionPreferences.Key.finderKeyNames,
            domain: .shared,
        )

        static let commands = SettingsSection(
            pane: .extensions,
            key: "settings.commands",
            optionKeys: ActionMenu.rows.map(\.titleKey),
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
