package import SwiftUI
import Backend
import Design
import Macros
import Operations
import Shared
import Substrate

enum PresetsPane {
    static let search = PaneSearch(
        optionKeys: [
            "settings.presets.archive", "settings.presets.compress", "settings.presets.unarchive",
            "settings.presets.addArchive", "settings.presets.addCompress", "settings.presets.addUnarchive",
        ],
        keywords: ["preset", "archive", "compress", "unarchive", "default", "last used"],
    )
}

enum PresetsSections {
    static func archive(_ side: ArchivePresetSide) -> SettingsSection {
        SettingsSection(
            pane: .template,
            key: side.titleKey,
            keyNames: [],
            domain: .standard,
        )
    }

    static let extract = SettingsSection(
        pane: .template,
        key: "settings.presets.unarchive",
        keyNames: [],
        domain: .standard,
    )

    static let all: [SettingsSection] = [archive(.archive), archive(.compress), extract]
}

package struct PresetsSettingsPane: View {
    let model: SettingsModel
    @State private var editing: PresetEditorTarget?
    @State private var deleting: PresetDeleteTarget?
    @State private var naming: ConfigurationNaming?
    @State private var nameDraft = ""

    package init(model: SettingsModel) { self.model = model }

    package var body: some View {
        SettingsPaneView {
            Form {
                archiveSection(.archive)
                archiveSection(.compress)
                extractSection
            }
            .groupedForm()
            .sheet(item: $editing) { target in
                switch target {
                case let .archivePreset(side, preset):
                    ArchivePresetEditor(
                        side: side,
                        preset: preset,
                        inheritedRuleCount: model.settings.exclusion.effectiveRules.count,
                        cancel: { editing = nil },
                        save: { save(preset: $0, side: side, replacing: preset.id) },
                    )

                case let .extract(preset):
                    ExtractPresetEditor(
                        preset: preset,
                        cancel: { editing = nil },
                        save: { saveExtractPreset($0, replacing: preset.id) },
                    )
                }
            }
            .alert(
                #localized("settings.presets.delete"),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            ) {
                Button(#localized("common.delete"), role: .destructive) {
                    switch deleting {
                    case let .archivePreset(side, preset):
                        archiveStore(side).storage.remove(preset.id)

                    case let .extract(preset):
                        extractStore.storage.remove(preset.id)

                    case nil:
                        break
                    }
                    deleting = nil
                }
                .accessibilityIdentifier("settings.presets.delete.confirm")
                Button(#localized("common.cancel"), role: .cancel) { deleting = nil }
                    .accessibilityIdentifier("settings.presets.delete.cancel")
            } message: { Text(#localized("settings.presets.deleteMessage")) }
            .alert(#localized("settings.presets.name"), isPresented: Binding(
                get: { naming != nil },
                set: { if !$0 { naming = nil } },
            )) {
                TextField(#localized("common.name"), text: $nameDraft)
                Button(#localized("common.cancel"), role: .cancel) { naming = nil }
                Button(#localized("common.save")) { commitNaming() }
            }
            .accessibilityIdentifier("settings.presets.root")
        }
    }

    private func archiveSection(_ side: ArchivePresetSide) -> some View {
        let store = archiveStore(side)
        let presets = store.storage.presets
        let prefix = "settings.presets.\(side.rawValue)"

        return Section {
            PresetSectionBody(
                isEmpty: presets.isEmpty,
                addTitle: side.addKey,
                addIdentifier: "\(prefix).add",
                onAdd: { editing = .archivePreset(side, side.blankPreset) },
            ) {
                Picker(#localized("settings.presets.defaultSelection"), selection: defaultChoice(store, side: side)) {
                    Text(#localized("settings.presets.lastUsed")).tag(PresetDefaultChoice.lastUsed)
                    ForEach(presets) { preset in
                        Text(configurationLabel(preset.name, preset.kind)).tag(PresetDefaultChoice.preset(preset.id))
                    }
                }
                .accessibilityIdentifier("\(prefix).defaultSelection")
            } rows: {
                ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                    PresetRow(
                        identifierPrefix: "\(prefix).\(preset.id)",
                        title: preset.name,
                        caption: "\(kindLabel(preset.kind)) \(preset.format.rawValue.uppercased())",
                        index: index,
                        count: presets.count,
                        kind: preset.kind,
                        isDefault: preset.isDefault,
                        actions: archiveActions(side: side, preset: preset, store: store),
                    )
                }
            }
        } header: {
            SettingsSectionHeader(PresetsSections.archive(side))
        } footer: {
            Text(#localized(side.footnoteKey))
        }
    }

    private var extractSection: some View {
        let store = extractStore
        let presets = store.storage.presets
        let prefix = "settings.presets.extract"

        return Section {
            PresetSectionBody(
                isEmpty: presets.isEmpty,
                addTitle: "settings.presets.addUnarchive",
                addIdentifier: "\(prefix).add",
                onAdd: { editing = .extract(ExtractPreset(name: "")) },
            ) {
                Picker(#localized("settings.presets.defaultSelection"), selection: extractDefaultChoice) {
                    Text(#localized("settings.presets.lastUsed")).tag(PresetDefaultChoice.lastUsed)
                    ForEach(presets) { preset in
                        Text(configurationLabel(preset.name, preset.kind)).tag(PresetDefaultChoice.preset(preset.id))
                    }
                }
                .accessibilityIdentifier("\(prefix).defaultSelection")
            } rows: {
                ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                    PresetRow(
                        identifierPrefix: "\(prefix).\(preset.id)",
                        title: preset.name,
                        caption: kindLabel(preset.kind),
                        index: index,
                        count: presets.count,
                        kind: preset.kind,
                        isDefault: preset.isDefault,
                        actions: extractActions(preset: preset, store: store),
                    )
                }
            }
        } header: {
            SettingsSectionHeader(PresetsSections.extract)
        } footer: {
            Text(#localized("settings.presets.unarchive.footnote"))
        }
    }

    private func archiveActions(
        side: ArchivePresetSide,
        preset: ArchivePreset,
        store: ArchivePresetWorkspace,
    ) -> PresetActions {
        PresetActions(
            edit: { editing = .archivePreset(side, preset) },
            rename: { beginRename(preset, side: side) },
            duplicate: {
                var copy = preset
                copy.id = UUID()
                copy.name += " " + #localized("settings.presets.copySuffix")
                copy.isDefault = false
                store.storage.append(copy)
            },
            makeDefault: { store.storage.makeDefault(preset.id) },
            freeze: { beginFreeze(preset, side: side) },
            delete: { deleting = .archivePreset(side, preset) },
            move: { offset in store.storage.move(preset.id, by: offset) },
        )
    }

    private func extractActions(
        preset: ExtractPreset,
        store: ExtractPresetWorkspace,
    ) -> PresetActions {
        PresetActions(
            edit: { editing = .extract(preset) },
            rename: { beginRename(preset) },
            duplicate: {
                var copy = preset
                copy.id = UUID()
                copy.name += " " + #localized("settings.presets.copySuffix")
                copy.isDefault = false
                store.storage.append(copy)
            },
            makeDefault: { store.storage.makeDefault(preset.id) },
            freeze: { beginFreeze(preset) },
            delete: { deleting = .extract(preset) },
            move: { offset in store.storage.move(preset.id, by: offset) },
        )
    }

    private func kindLabel(_ kind: ConfigurationKind) -> String {
        #localized(kind == .prefab ? "settings.presets.kind.prefab" : "settings.presets.kind.preset")
    }

    private func configurationLabel(_ name: String, _ kind: ConfigurationKind) -> String {
        "\(kindLabel(kind)) \(name)"
    }

    private func beginFreeze(_ preset: ArchivePreset, side: ArchivePresetSide) {
        nameDraft = preset.name
        naming = .freezeArchive(side, preset)
    }

    private func beginFreeze(_ preset: ExtractPreset) {
        nameDraft = preset.name
        naming = .freezeExtract(preset)
    }

    private func beginRename(_ preset: ArchivePreset, side: ArchivePresetSide) {
        nameDraft = preset.name
        naming = .renameArchive(side, preset)
    }

    private func beginRename(_ preset: ExtractPreset) {
        nameDraft = preset.name
        naming = .renameExtract(preset)
    }

    private func commitNaming() {
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard !name.isEmpty, let naming else { return }

        switch naming {
        case let .freezeArchive(side, preset):
            var frozen = preset
            frozen.id = UUID()
            frozen.name = name
            frozen.kind = .preset
            frozen.isDefault = false
            archiveStore(side).storage.append(frozen)

        case let .freezeExtract(preset):
            var frozen = preset
            frozen.id = UUID()
            frozen.name = name
            frozen.kind = .preset
            frozen.isDefault = false
            extractStore.storage.append(frozen)

        case let .renameArchive(side, preset):
            var renamed = preset
            renamed.name = name
            archiveStore(side).storage.replace(renamed)

        case let .renameExtract(preset):
            var renamed = preset
            renamed.name = name
            extractStore.storage.replace(renamed)
        }
    }

    private func archiveStore(_ side: ArchivePresetSide) -> ArchivePresetWorkspace {
        switch side {
        case .archive:
            model.settings.archivePresetWorkspace

        case .compress:
            model.settings.compressPresetWorkspace
        }
    }

    private var extractStore: ExtractPresetWorkspace {
        model.settings.extractPresetWorkspace
    }

    private func defaultChoice(
        _ workspace: ArchivePresetWorkspace,
        side: ArchivePresetSide,
    ) -> Binding<PresetDefaultChoice> {
        Binding(
            get: { workspace.pinnedDefaultID.map(PresetDefaultChoice.preset) ?? .lastUsed },
            set: { choice in
                switch (side, choice) {
                case let (.archive, .preset(id)):
                    workspace.storage.makeDefault(id)
                    model.settings.archiveSelectionPolicy(.specific)

                case (.archive, .lastUsed):
                    model.settings.archiveSelectionPolicy(.lastUsed)

                case let (.compress, .preset(id)):
                    workspace.storage.makeDefault(id)
                    model.settings.compressSelectionPolicy(.specific)

                case (.compress, .lastUsed):
                    model.settings.compressSelectionPolicy(.lastUsed)
                }
            },
        )
    }

    private var extractDefaultChoice: Binding<PresetDefaultChoice> {
        let workspace = extractStore
        return Binding(
            get: { workspace.pinnedDefaultID.map(PresetDefaultChoice.preset) ?? .lastUsed },
            set: { choice in
                switch choice {
                case let .preset(id):
                    workspace.storage.makeDefault(id)
                    model.settings.extractSelectionPolicy(.specific)

                case .lastUsed:
                    model.settings.extractSelectionPolicy(.lastUsed)
                }
            },
        )
    }

    private func save(preset: ArchivePreset, side: ArchivePresetSide, replacing id: UUID) {
        var saved = preset
        saved.id = id
        archiveStore(side).storage.replace(saved)
        editing = nil
    }

    private func saveExtractPreset(_ preset: ExtractPreset, replacing id: UUID) {
        var saved = preset
        saved.id = id
        extractStore.storage.replace(saved)
        editing = nil
    }
}

enum ArchivePresetSide: String {
    case archive = "archive"
    case compress = "compress"

    var titleKey: String { "settings.presets.\(rawValue)" }
    var addKey: String { "settings.presets.add\(rawValue.capitalized)" }
    var footnoteKey: String { "settings.presets.\(rawValue).footnote" }

    var allowsFormat: (Format) -> Bool {
        switch self {
        case .archive:
            \.supportsArchiveCreation

        case .compress:
            { !$0.isContainer }
        }
    }

    var blankPreset: ArchivePreset {
        switch self {
        case .archive:
            ArchivePreset(name: "", format: .zip)

        case .compress:
            ArchivePreset(name: "", format: .gzip)
        }
    }
}

private struct PresetSectionBody<Picker: View, Rows: View>: View {
    let isEmpty: Bool
    let addTitle: String
    let addIdentifier: String
    let onAdd: () -> Void
    @ContentBuilder var picker: Picker
    @ContentBuilder var rows: Rows

    var body: some View {
        if isEmpty {
            HStack {
                addButton
                Spacer()
                Text(#localized("settings.presets.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            picker
            rows
            addButton
        }
    }

    private var addButton: some View {
        Button(#localized(addTitle), action: onAdd)
            .accessibilityIdentifier(addIdentifier)
    }
}

private struct PresetActions {
    let edit: () -> Void
    let rename: () -> Void
    let duplicate: () -> Void
    let makeDefault: () -> Void
    let freeze: () -> Void
    let delete: () -> Void
    let move: (Int) -> Void
}

private struct PresetRow: View {
    let identifierPrefix: String
    let title: String
    let caption: String
    let index: Int
    let count: Int
    let kind: ConfigurationKind
    let isDefault: Bool
    let actions: PresetActions

    var body: some View {
        ListRow(
            title: { Text(title) },
            caption: {
                Text(verbatim: caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            },
            trailing: {
                HStack(spacing: Dimensions.Layout.base) {
                    RowReorderButtons(
                        canMoveUp: index > 0,
                        canMoveDown: index < count - 1,
                        onUp: { actions.move(-1) },
                        onDown: { actions.move(1) },
                        identifierPrefix: identifierPrefix,
                    )
                    if isDefault {
                        Image(systemName: "checkmark").accessibilityLabel(#localized("settings.presets.default"))
                    }
                    Menu {
                        if kind == .prefab {
                            Button(#localized("settings.presets.edit"), action: actions.edit)
                                .accessibilityIdentifier("\(identifierPrefix).edit")
                        } else {
                            Button(#localized("settings.presets.rename"), action: actions.rename)
                                .accessibilityIdentifier("\(identifierPrefix).rename")
                        }
                        Button(#localized("settings.presets.duplicate"), action: actions.duplicate)
                            .accessibilityIdentifier("\(identifierPrefix).duplicate")
                        Button(#localized("settings.presets.makeDefault"), action: actions.makeDefault)
                            .accessibilityIdentifier("\(identifierPrefix).makeDefault")
                        if kind == .prefab {
                            Button(#localized("settings.presets.freeze"), action: actions.freeze)
                                .accessibilityIdentifier("\(identifierPrefix).freeze")
                        }
                        Divider()
                        Button(#localized("common.delete"), role: .destructive, action: actions.delete)
                            .accessibilityIdentifier("\(identifierPrefix).delete")
                    } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel(#localized("settings.presets.actions"))
                        .accessibilityIdentifier("\(identifierPrefix).actions")
                }
            },
        )
    }
}

private enum PresetEditorTarget: Identifiable {
    case archivePreset(ArchivePresetSide, ArchivePreset)
    case extract(ExtractPreset)

    var id: String {
        switch self {
        case let .archivePreset(side, preset):
            "\(side.rawValue).\(preset.id)"

        case let .extract(preset):
            "extract.\(preset.id)"
        }
    }
}

private enum PresetDefaultChoice: Hashable {
    case lastUsed
    case preset(UUID)
}

private enum ConfigurationNaming: Identifiable {
    case freezeArchive(ArchivePresetSide, ArchivePreset)
    case renameArchive(ArchivePresetSide, ArchivePreset)
    case freezeExtract(ExtractPreset)
    case renameExtract(ExtractPreset)

    var id: String {
        switch self {
        case let .freezeArchive(_, preset):
            "freeze.archive.\(preset.id)"

        case let .renameArchive(_, preset):
            "rename.archive.\(preset.id)"

        case let .freezeExtract(preset):
            "freeze.extract.\(preset.id)"

        case let .renameExtract(preset):
            "rename.extract.\(preset.id)"
        }
    }
}

private enum PresetDeleteTarget {
    case archivePreset(ArchivePresetSide, ArchivePreset)
    case extract(ExtractPreset)
}
