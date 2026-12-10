#if canImport(AppKit)
    package import SwiftUI
    import Backend
    import Design
    import Foundation
    import Macros
    import Shared

    @MemberwiseInit(access: "internal")
    struct ShortcutsSettingsPane: View {
        @Bindable private var model: SettingsModel

        @State private var duplicates: Set<CommandKey> = []

        private var scheme: CommandKeyScheme {
            $model.settings.commandKeyScheme.wrappedValue
        }

        private func refreshConflicts() {
            duplicates = WorkbenchCommand.duplicateKeys(
                for: scheme,
                overrides: $model.settings.commandShortcuts.wrappedValue,
            )
        }

        var body: some View {
            SettingsPaneView {
                Form {
                    Section {
                        Picker(selection: $model.settings.commandKeyScheme) {
                            Text(#localized("settings.shortcuts.schemeCommander"))
                                .tag(CommandKeyScheme.commander)
                            Text(#localized("settings.shortcuts.schemeFinder"))
                                .tag(CommandKeyScheme.finder)
                        } label: {
                            Text(#localized("settings.shortcuts.scheme"))
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("settings.shortcuts.scheme")

                        ForEach(WorkbenchCommand.remappable, id: \.self) { command in
                            ShortcutRecorderRow(
                                command: command,
                                scheme: scheme,
                                overrides: $model.settings.commandShortcuts,
                                duplicates: duplicates,
                                isForced: model.settings.isForced(
                                    AppSettingsModel.Key.commandShortcutsName,
                                    in: .standard,
                                ),
                            )
                        }
                    } header: {
                        SettingsSectionHeader(ShortcutsSections.keyboard)
                    } footer: {
                        Text(#localized("settings.shortcuts.grammarFootnote"))
                    }
                    .onAppear { refreshConflicts() }
                    .onChange(of: $model.settings.commandShortcuts.wrappedValue) { refreshConflicts() }
                    .onChange(of: scheme) { refreshConflicts() }
                }
                .groupedForm()
            }
        }
    }

    enum ShortcutsSections {
        static let keyboard = SettingsSection(
            pane: .shortcuts,
            key: "settings.shortcuts.keyboardSection",
            keywords: ["keyboard", "shortcuts", "hotkey", "remap"],
            keyNames: [
                AppSettingsModel.Key.commandShortcutsName,
                AppSettingsModel.Key.commandKeySchemeName,
            ],
        )

        static let all: [SettingsSection] = [keyboard]
    }

    struct ShortcutRecorderRow: View {
        let command: WorkbenchCommand
        let scheme: CommandKeyScheme
        @Binding var overrides: [String: String]
        var duplicates: Set<CommandKey> = []
        var isForced = false

        private var key: CommandKey? {
            command.key(for: scheme, overrides: overrides)
        }

        private var isOverridden: Bool {
            overrides[command.rawValue] != nil
        }

        private var isConflicting: Bool {
            key.map(duplicates.contains) ?? false
        }

        private var fallsBackToFinder: Bool {
            scheme == .commander && !isOverridden && command.borrowsFinderKey
        }

        var body: some View {
            ValueRow(Text(#localized(command.remappableLabelKey))) {
                HStack(alignment: .firstTextBaseline, spacing: Dimensions.Layout.base) {
                    ShortcutRecorder(key: key, isForced: isForced) { captured in
                        if let captured {
                            overrides[command.rawValue] = captured.token
                        } else {
                            overrides.removeValue(forKey: command.rawValue)
                        }
                    }
                    .frame(width: 110, height: 24)
                    .overlay {
                        if isConflicting {
                            RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
                                .strokeBorder(Palette.destructive, lineWidth: 1)
                        }
                    }
                    .help(isConflicting ? #localized("settings.shortcuts.invalidWarning") : "")
                    .accessibilityLabel(Text(#localized(command.remappableLabelKey)))
                    .accessibilityIdentifier("settings.shortcuts.\(command.rawValue).record")

                    if fallsBackToFinder {
                        Text(verbatim: "Finder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button(#localized("common.reset")) {
                        overrides.removeValue(forKey: command.rawValue)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!isOverridden || isForced)
                    .accessibilityIdentifier("settings.shortcuts.\(command.rawValue).clear")
                }
            }
        }
    }
#endif
