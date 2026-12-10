package import SwiftUI
import Backend
import Design
import Macros
import Operations
import Shared
import Substrate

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
