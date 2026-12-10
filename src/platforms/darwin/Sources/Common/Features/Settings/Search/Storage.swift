package import SwiftUI
import Backend
import Macros
import Shared

extension GeneralSections {
    static let searchIndex = SettingsSection(
        pane: .general,
        key: "settings.searchIndex",
        optionKeys: ["settings.entryIndex"],
        keywords: ["search", "index", "storage", "database", "sqlite", "mmap", "snapshot"],
        scope: .standard,
        keyNames: [AppSettingsModel.Key.entryIndexBackendName],
    )
}

package struct SearchIndexSettingsSection: View {
    @Bindable private var model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    package var body: some View {
        Section {
            SettingsPaidPickerRow(
                label: "settings.entryIndex",
                value: $model.settings.entryIndexBackend,
                options: EntryIndex.Backend.allCases,
                identifier: "settings.general.entryIndex",
            ) { $0.titleKey }
        } header: {
            SettingsSectionHeader(GeneralSections.searchIndex)
        } footer: {
            Text(#localized("settings.entryIndexFootnote"))
        }
    }
}

extension EntryIndex.Backend {
    var titleKey: String {
        switch self {
        case .database:
            "settings.entryIndex.database"

        case .mapped:
            "settings.entryIndex.mapped"
        }
    }
}
