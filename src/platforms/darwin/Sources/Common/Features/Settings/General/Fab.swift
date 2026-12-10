#if canImport(UIKit)
    package import SwiftUI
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
                    #localized("settings.fab.defaultAction"),
                    selection: $model.settings.fabDefaultAction,
                ) {
                    ForEach(FabAction.allCases, id: \.self) { action in
                        Text(fabActionLabel(action)).tag(action)
                    }
                }
                .disabledIfForced(AppSettingsModel.Key.fabDefaultActionName, in: .standard)
                .accessibilityIdentifier("settings.general.fab.defaultAction")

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
        static let fab = SettingsSection(
            pane: .general,
            key: "settings.fab.title",
            optionKeys: [
                "settings.fab.defaultAction",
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
