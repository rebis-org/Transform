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
    @State private var editing: PresetTarget?
    @State private var deleting: PresetTarget?
    @State private var naming: NamingRequest?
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
                target.editor(
                    inheritedRuleCount: model.settings.exclusion.effectiveRules.count,
                    cancel: { editing = nil },
                    saveArchive: { save($0, at: target) },
                    saveExtract: { save($0, at: target) },
                )
            }
            .alert(
                #localized("settings.presets.delete"),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            ) {
                Button(#localized("common.delete"), role: .destructive) {
                    deleting?.remove(from: model)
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
        let workspace = model.presetWorkspace(side)
        let presets = workspace.storage.presets
        let prefix = "settings.presets.\(side.rawValue)"

        return presetSection(
            presets,
            labels: PresetSectionLabels(
                section: PresetsSections.archive(side),
                prefix: prefix,
                addKey: side.addKey,
                footnoteKey: side.footnoteKey,
            ),
            name: { $0.name },
            caption: { "\(configurationKindLabel($0.kind)) \($0.format.rawValue.uppercased())" },
            kind: { $0.kind },
            defaultSelection: defaultSelection(workspace: workspace, side: side),
            onAdd: { editing = .archive(side, side.blankPreset) },
            actions: { actions(for: .archive(side, $0)) },
        )
    }

    private var extractSection: some View {
        let workspace = model.extractPresetWorkspace
        let presets = workspace.storage.presets
        let prefix = "settings.presets.extract"

        return presetSection(
            presets,
            labels: PresetSectionLabels(
                section: PresetsSections.extract,
                prefix: prefix,
                addKey: "settings.presets.addUnarchive",
                footnoteKey: "settings.presets.unarchive.footnote",
            ),
            name: { $0.name },
            caption: { configurationKindLabel($0.kind) },
            kind: { $0.kind },
            defaultSelection: extractDefaultSelection,
            onAdd: { editing = .extract(ExtractPreset(name: "")) },
            actions: { actions(for: .extract($0)) },
        )
    }

    private func actions(for target: PresetTarget) -> PresetActions {
        PresetActions(
            edit: { editing = target },
            rename: { beginNaming(target, freeze: false) },
            duplicate: { target.duplicate(in: model) },
            makeDefault: { target.makeDefault(in: model) },
            freeze: { beginNaming(target, freeze: true) },
            delete: { deleting = target },
            move: { target.move(by: $0, in: model) },
        )
    }

    private func defaultSelection(
        workspace: ArchivePresetWorkspace,
        side: ArchivePresetSide,
    ) -> Binding<PresetDefaultChoice> {
        let model = model
        return Binding(
            get: { workspace.pinnedDefaultID.map(PresetDefaultChoice.preset) ?? .lastUsed },
            set: { choice in
                switch choice {
                case let .preset(id):
                    workspace.storage.makeDefault(id)
                    model.applyPresetSelection(.specific, side)

                case .lastUsed:
                    model.applyPresetSelection(.lastUsed, side)
                }
            },
        )
    }

    private var extractDefaultSelection: Binding<PresetDefaultChoice> {
        let workspace = model.extractPresetWorkspace
        let model = model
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

    private func beginNaming(_ target: PresetTarget, freeze: Bool) {
        nameDraft = target.name
        let model = model
        naming = NamingRequest(id: "\(freeze ? "freeze" : "rename").\(target.id)") { name in
            target.apply(name: name, freeze: freeze, to: model)
        }
    }

    private func commitNaming() {
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard !name.isEmpty, let naming else { return }

        naming.commit(name)
    }

    private func save(_ preset: ArchivePreset, at target: PresetTarget) {
        guard case let .archive(side, existing) = target else { return }

        var saved = preset
        saved.id = existing.id
        model.presetWorkspace(side).storage.replace(saved)
        editing = nil
    }

    private func save(_ preset: ExtractPreset, at target: PresetTarget) {
        guard case .extract = target else { return }

        model.extractPresetWorkspace.storage.replace(preset)
        editing = nil
    }
}

enum ArchivePresetSide: String, Sendable {
    case archive = "archive"
    case compress = "compress"

    struct Specification {
        let allowsFormat: (Format) -> Bool
        let blank: ArchivePreset
        let workspace: @MainActor (AppSettingsModel) -> ArchivePresetWorkspace
        let applySelection: @MainActor (AppSettingsModel, PresetSelectionPolicy) -> Void
    }

    var titleKey: String { "settings.presets.\(rawValue)" }
    var addKey: String { "settings.presets.add\(rawValue.capitalized)" }
    var footnoteKey: String { "settings.presets.\(rawValue).footnote" }

    var specification: Specification {
        switch self {
        case .archive:
            Specification(
                allowsFormat: \.supportsArchiveCreation,
                blank: ArchivePreset(name: "", format: .zip),
                workspace: { $0.archivePresetWorkspace },
                applySelection: { $0.archiveSelectionPolicy($1) },
            )

        case .compress:
            Specification(
                allowsFormat: { !$0.isContainer },
                blank: ArchivePreset(name: "", format: .gzip),
                workspace: { $0.compressPresetWorkspace },
                applySelection: { $0.compressSelectionPolicy($1) },
            )
        }
    }

    var allowsFormat: (Format) -> Bool { specification.allowsFormat }
    var blankPreset: ArchivePreset { specification.blank }
}

private func configurationKindLabel(_ kind: ConfigurationKind) -> String {
    #localized(kind == .prefab ? "settings.presets.kind.prefab" : "settings.presets.kind.preset")
}

private struct PresetSectionLabels {
    let section: SettingsSection
    let prefix: String
    let addKey: String
    let footnoteKey: String
}

@MainActor
private func presetSection<Preset: OperationPreset>(
    _ presets: [Preset],
    labels: PresetSectionLabels,
    name: @escaping (Preset) -> String,
    caption: @escaping (Preset) -> String,
    kind: @escaping (Preset) -> ConfigurationKind,
    defaultSelection: Binding<PresetDefaultChoice>,
    onAdd: @escaping () -> Void,
    actions: @escaping (Preset) -> PresetActions,
) -> some View {
    Section {
        PresetSectionBody(
            isEmpty: presets.isEmpty,
            addTitle: labels.addKey,
            addIdentifier: "\(labels.prefix).add",
            onAdd: onAdd,
        ) {
            Picker(#localized("settings.presets.defaultSelection"), selection: defaultSelection) {
                Text(#localized("settings.presets.lastUsed")).tag(PresetDefaultChoice.lastUsed)
                ForEach(presets) { preset in
                    Text("\(configurationKindLabel(kind(preset))) \(name(preset))")
                        .tag(PresetDefaultChoice.preset(preset.id))
                }
            }
            .accessibilityIdentifier("\(labels.prefix).defaultSelection")
        } rows: {
            ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                PresetRow(
                    identifierPrefix: "\(labels.prefix).\(preset.id)",
                    title: name(preset),
                    caption: caption(preset),
                    index: index,
                    count: presets.count,
                    kind: kind(preset),
                    isDefault: preset.isDefault,
                    actions: actions(preset),
                )
            }
        }
    } header: {
        SettingsSectionHeader(labels.section)
    } footer: {
        Text(#localized(labels.footnoteKey))
    }
}

private enum PresetTarget: Identifiable, Sendable {
    case archive(ArchivePresetSide, ArchivePreset)
    case extract(ExtractPreset)

    var id: String {
        switch self {
        case let .archive(side, preset):
            "\(side.rawValue).\(preset.id)"

        case let .extract(preset):
            "extract.\(preset.id)"
        }
    }

    var name: String {
        switch self {
        case let .archive(_, preset):
            preset.name

        case let .extract(preset):
            preset.name
        }
    }

    @MainActor
    func editor(
        inheritedRuleCount: Int,
        cancel: @escaping () -> Void,
        saveArchive: @escaping (ArchivePreset) -> Void,
        saveExtract: @escaping (ExtractPreset) -> Void,
    ) -> AnyView {
        switch self {
        case let .archive(side, preset):
            AnyView(ArchivePresetEditor(
                side: side,
                preset: preset,
                inheritedRuleCount: inheritedRuleCount,
                cancel: cancel,
                save: saveArchive,
            ))

        case let .extract(preset):
            AnyView(ExtractPresetEditor(preset: preset, cancel: cancel, save: saveExtract))
        }
    }

    @MainActor
    func remove(from model: SettingsModel) {
        switch self {
        case let .archive(side, preset):
            model.presetWorkspace(side).storage.remove(preset.id)

        case let .extract(preset):
            model.extractPresetWorkspace.storage.remove(preset.id)
        }
    }

    @MainActor
    func duplicate(in model: SettingsModel) {
        switch self {
        case let .archive(side, preset):
            var copy = preset
            copy.id = UUID()
            copy.name += " " + #localized("settings.presets.copySuffix")
            copy.isDefault = false
            model.presetWorkspace(side).storage.append(copy)

        case let .extract(preset):
            var copy = preset
            copy.id = UUID()
            copy.name += " " + #localized("settings.presets.copySuffix")
            copy.isDefault = false
            model.extractPresetWorkspace.storage.append(copy)
        }
    }

    @MainActor
    func makeDefault(in model: SettingsModel) {
        switch self {
        case let .archive(side, preset):
            model.presetWorkspace(side).storage.makeDefault(preset.id)

        case let .extract(preset):
            model.extractPresetWorkspace.storage.makeDefault(preset.id)
        }
    }

    @MainActor
    func move(by offset: Int, in model: SettingsModel) {
        switch self {
        case let .archive(side, preset):
            model.presetWorkspace(side).storage.move(preset.id, by: offset)

        case let .extract(preset):
            model.extractPresetWorkspace.storage.move(preset.id, by: offset)
        }
    }

    @MainActor
    func apply(name: String, freeze: Bool, to model: SettingsModel) {
        switch self {
        case let .archive(side, preset):
            var preset = preset
            if freeze {
                preset.id = UUID()
                preset.kind = .preset
                preset.isDefault = false
            }
            preset.name = name
            if freeze {
                model.presetWorkspace(side).storage.append(preset)
            } else {
                model.presetWorkspace(side).storage.replace(preset)
            }

        case let .extract(preset):
            var preset = preset
            if freeze {
                preset.id = UUID()
                preset.kind = .preset
                preset.isDefault = false
            }
            preset.name = name
            if freeze {
                model.extractPresetWorkspace.storage.append(preset)
            } else {
                model.extractPresetWorkspace.storage.replace(preset)
            }
        }
    }
}

private struct NamingRequest: Identifiable {
    let id: String
    let commit: @MainActor @Sendable (String) -> Void
}

private enum PresetDefaultChoice: Hashable {
    case lastUsed
    case preset(UUID)
}

extension SettingsModel {
    fileprivate func presetWorkspace(_ side: ArchivePresetSide) -> ArchivePresetWorkspace {
        side.specification.workspace(settings)
    }

    fileprivate var extractPresetWorkspace: ExtractPresetWorkspace {
        settings.extractPresetWorkspace
    }

    fileprivate func applyPresetSelection(_ policy: PresetSelectionPolicy, _ side: ArchivePresetSide) {
        side.specification.applySelection(settings, policy)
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

private struct PresetEditorFrame<Fields: View>: View {
    let title: String
    let canSave: Bool
    let identifierPrefix: String
    let onSave: () -> Void
    let onCancel: () -> Void
    @ContentBuilder var fields: Fields

    var body: some View {
        #if canImport(AppKit)
            SheetFrame(
                title: title,
                primaryTitle: #localized("common.save"),
                isPrimaryEnabled: canSave,
                onPrimary: onSave,
                onCancel: onCancel,
            ) { fields }
                .frame(width: Dimensions.EditorSheet.formWidth)
                .frame(minHeight: Dimensions.EditorSheet.minHeight)
        #else
            Form {
                fields
                buttons
            }
            .padding()
            .frame(maxWidth: Dimensions.EditorSheet.formWidth)
        #endif
    }

    #if !canImport(AppKit)
        private var buttons: some View {
            HStack {
                Spacer()
                Button(#localized("common.cancel"), role: .cancel, action: onCancel)
                    .accessibilityIdentifier("\(identifierPrefix).cancel")
                Button(#localized("common.save"), action: onSave)
                    .disabled(!canSave)
                    .accessibilityIdentifier("\(identifierPrefix).save")
            }
        }
    #endif
}

struct ArchivePresetEditor: View {
    let side: ArchivePresetSide

    let inheritedRuleCount: Int
    let cancel: () -> Void
    let save: (ArchivePreset) -> Void
    @State private var draft: ArchivePreset
    @State private var options: ArchiveOperationOptions

    init(
        side: ArchivePresetSide,
        preset: ArchivePreset,
        inheritedRuleCount: Int,
        cancel: @escaping () -> Void,
        save: @escaping (ArchivePreset) -> Void,
    ) {
        self.side = side
        self.inheritedRuleCount = inheritedRuleCount
        self.cancel = cancel
        self.save = save
        _draft = State(initialValue: preset)
        _options = State(initialValue: Self.makeOptions(for: preset))
    }

    var body: some View {
        PresetEditorFrame(
            title: #localized(draft.name.isEmpty ? side.addKey : "settings.presets.edit"),
            canSave: canSave,
            identifierPrefix: identifierPrefix,
            onSave: saveDraft,
            onCancel: cancel,
        ) {
            fields
        }
    }

    private var identifierPrefix: String { "settings.presets.\(side.rawValue)" }

    @ContentBuilder private var fields: some View {
        TextField(#localized("common.name"), text: $draft.name)
            .accessibilityIdentifier("\(identifierPrefix).name")
        Picker(#localized("common.format"), selection: $draft.format) {
            ForEach(Format.allCases.filter(side.allowsFormat), id: \.self) {
                Text($0.rawValue.uppercased()).tag($0)
            }
        }
        .accessibilityIdentifier("\(identifierPrefix).format")
        CompressionOptionsEditor(
            options: $options,
            format: draft.format,
            showsOperationOnlyOptions: false,
            identifierPrefix: identifierPrefix,
            inheritedRuleCount: inheritedRuleCount,
        )
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveDraft() {
        var draft = draft
        OperationPresetProjection.capture(options, into: &draft)
        save(draft)
    }

    private static func makeOptions(for preset: ArchivePreset) -> ArchiveOperationOptions {
        var options = ArchiveOperationOptions()
        OperationPresetProjection.apply(preset, to: &options)
        return options
    }
}

struct ExtractPresetEditor: View {
    let preset: ExtractPreset
    let cancel: () -> Void
    let save: (ExtractPreset) -> Void
    @State private var draft: ExtractPreset

    init(preset: ExtractPreset, cancel: @escaping () -> Void, save: @escaping (ExtractPreset) -> Void) {
        self.preset = preset
        self.cancel = cancel
        self.save = save
        _draft = State(initialValue: preset)
    }

    var body: some View {
        PresetEditorFrame(
            title: #localized(preset.name.isEmpty ? "settings.presets.addUnarchive" : "settings.presets.edit"),
            canSave: canSave,
            identifierPrefix: "settings.presets.extract",
            onSave: { save(draft) },
            onCancel: cancel,
        ) {
            fields
        }
    }

    @ContentBuilder private var fields: some View {
        TextField(#localized("common.name"), text: $draft.name)
            .accessibilityIdentifier("settings.presets.extract.name")

        Stepper(
            "\(#localized("options.stripComponents")): \(draft.stripComponents)",
            value: $draft.stripComponents,
            in: 0 ... 64,
        )
        .accessibilityIdentifier("settings.presets.extract.stripComponents")
        Toggle(#localized("settings.archives.allowBackslashes"), isOn: $draft.allowBackslashes)
            .accessibilityIdentifier("settings.presets.extract.allowBackslashes")
        Toggle(#localized("options.excludeEmptyTARDirectories"), isOn: $draft.excludeEmptyDirectories)
            .accessibilityIdentifier("settings.presets.extract.excludeEmptyDirectories")
        Toggle(#localized("options.ignoreTARModes"), isOn: $draft.ignoreModes)
            .accessibilityIdentifier("settings.presets.extract.ignoreModes")
        Picker(#localized("settings.symlinks"), selection: $draft.symlinkPolicy) {
            Text(#localized("settings.reject")).tag(StdKitSymlinkPolicy.reject)
            Text(#localized("settings.skip")).tag(StdKitSymlinkPolicy.skip)
            Text(#localized("settings.archiveAsFile")).tag(StdKitSymlinkPolicy.archiveAsFile)
        }
        .accessibilityIdentifier("settings.presets.extract.symlinks")
        Toggle(#localized("settings.packageDescendants"), isOn: $draft.packageDescendants)
            .accessibilityIdentifier("settings.presets.extract.packageDescendants")
        Picker(#localized("settings.duplicateNames"), selection: $draft.duplicateNaming) {
            Text(#localized("settings.appendCounter")).tag(StdKitDuplicateNaming.appendCounter)
            Text(#localized("settings.replace")).tag(StdKitDuplicateNaming.replace)
        }
        .accessibilityIdentifier("settings.presets.extract.duplicateNames")
        SettingsOctalRow(#localized("settings.fileMode"), mode: fileMode)
            .accessibilityIdentifier("settings.presets.extract.fileMode")
        SettingsOctalRow(#localized("settings.directoryMode"), mode: directoryMode)
            .accessibilityIdentifier("settings.presets.extract.directoryMode")
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var fileMode: Binding<UInt32> {
        Binding(get: { UInt32(draft.fileMode) }, set: { draft.fileMode = UInt16(clamping: $0) })
    }

    private var directoryMode: Binding<UInt32> {
        Binding(get: { UInt32(draft.directoryMode) }, set: { draft.directoryMode = UInt16(clamping: $0) })
    }
}
