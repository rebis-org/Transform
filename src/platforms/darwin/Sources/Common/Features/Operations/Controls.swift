package import SwiftUI
import Backend
import Design
import Macros
import Shared
import UniformTypeIdentifiers

extension Binding where Value == ArchiveOperationOptions {
    func field<Member>(_ keyPath: WritableKeyPath<ArchiveOperationOptions, Member>) -> Binding<Member> {
        Binding<Member>(
            get: { wrappedValue[keyPath: keyPath] },
            set: { wrappedValue[keyPath: keyPath] = $0 },
        )
    }

    var password: Binding<String?> {
        Binding<String?>(
            get: { wrappedValue.encryption?.password },
            set: { new in
                guard let new, !new.isEmpty else {
                    wrappedValue.encryption = nil
                    return
                }

                var encryption = wrappedValue.encryption ?? StdKitEncryptionOptions()
                encryption.password = new
                wrappedValue.encryption = encryption
            },
        )
    }

    func encryptionField(_ keyPath: WritableKeyPath<StdKitEncryptionOptions, UInt64>) -> Binding<UInt64> {
        Binding<UInt64>(
            get: { wrappedValue.encryption?[keyPath: keyPath] ?? 0 },
            set: { new in
                guard var encryption = wrappedValue.encryption else { return }

                encryption[keyPath: keyPath] = new
                wrappedValue.encryption = encryption
            },
        )
    }

    var training: Binding<StdKitZdictTrainingOptions> {
        Binding<StdKitZdictTrainingOptions>(
            get: { wrappedValue.zstdDictionaryTraining ?? .blank },
            set: { wrappedValue.zstdDictionaryTraining = $0 },
        )
    }
}

extension Binding {
    func defaulted<Wrapped>(_ fallback: Wrapped) -> Binding<Wrapped> where Value == Wrapped? {
        Binding<Wrapped>(
            get: { wrappedValue ?? fallback },
            set: { wrappedValue = $0 },
        )
    }
}

struct StepperField: View {
    let title: String
    @Binding var value: UInt64
    let range: ClosedRange<UInt64>
    let step: Int

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            ValueRow(Text(verbatim: title)) {
                Text(verbatim: formattedValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var formattedValue: String {
        Int64(clamping: value).formatted(.number.locale(Formatting.presentationLocale))
    }
}

struct PasswordSecureField: View {
    @Binding var password: String?
    var warning: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.compact) {
            SecureField(#localized("common.password"), text: Binding(
                get: { password ?? "" },
                set: { password = $0.isEmpty ? nil : $0 },
            ))
            .focused($isFocused)

            if let warning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(Palette.warning)
            } else if password == nil {
                Text(#localized("settings.leavePasswordBlankCreateUnencryptedBundle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if warning != nil {
                isFocused = true
            }
        }
        .onChange(of: warning) { _, current in
            if current != nil {
                isFocused = true
            }
        }
    }
}

struct SafetyLimitPicker: View {
    @Binding var resourceLimit: UInt64
    @State private var usesCustomField = false

    private enum Choice: Hashable {
        case preset(UInt64)
        case custom
    }

    private struct Preset {
        let value: UInt64
        let titleKey: String
    }

    private static let presets = [
        Preset(value: 0, titleKey: "options.safetyLimit.unlimited"),
        Preset(value: UInt64(100) << 20, titleKey: "options.safetyLimit.100MB"),
        Preset(value: UInt64(1) << 30, titleKey: "options.safetyLimit.1GB"),
        Preset(value: UInt64(4) << 30, titleKey: "options.safetyLimit.4GB"),
    ]

    private var selection: Choice {
        if usesCustomField {
            return .custom
        }
        return Self.presets.contains { $0.value == resourceLimit } ? .preset(resourceLimit) : .custom
    }

    var body: some View {
        Picker(#localized("options.safetyLimit"), selection: Binding(
            get: { selection },
            set: { newValue in
                guard case let .preset(value) = newValue else {
                    usesCustomField = true
                    return
                }

                usesCustomField = false
                resourceLimit = value
            },
        )) {
            ForEach(Self.presets, id: \.value) { preset in
                Text(#localized(preset.titleKey)).tag(Choice.preset(preset.value))
            }
            Text(#localized("options.safetyLimit.custom")).tag(Choice.custom)
        }

        if case .custom = selection {
            SettingsNumberRow(
                #localized("options.safetyLimit.custom"),
                value: $resourceLimit,
                format: .number,
                meaning: Text(verbatim: "\(Formatting.byteCount(resourceLimit))"),
            )
        }
    }
}

struct ImportButton: View {
    let identifier: String?
    let onPick: (URL) -> Void

    @State private var isImporting = false

    var body: some View {
        Button(#localized("sheet.choose")) {
            isImporting = true
        }
        .accessibilityIdentifier(identifier)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            guard case let .success(url) = result else { return }

            onPick(url)
        }
    }
}

struct DictionaryFileRow: View {
    @Binding var data: Data
    var identifierPrefix: String?
    var titleKey = "options.lzmaDictionary"
    @State private var name = ""
    @State private var pick: Pick?

    private struct Pick: Equatable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        let content = Self.chromeContent(name: name)

        return LabeledContent(#localized(titleKey)) {
            ListRow(
                iconSpacing: 0,
                contentSpacing: 8,
                expands: false,
                title: {
                    Text(content.title)
                        .foregroundStyle(name.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                },
                trailing: {
                    HStack(spacing: Dimensions.Layout.base) {
                        ImportButton(identifier: identifierPrefix.map { "\($0).choose" }) { url in
                            pick = Pick(url: url)
                        }

                        if !data.isEmpty {
                            Button(#localized("common.reset")) {
                                data = Data()
                                name = ""
                            }
                            .accessibilityIdentifier(identifierPrefix.map { "\($0).clear" })
                        }
                    }
                },
            )
        }.accessibilityIdentifier(identifierPrefix)
            .task(id: pick?.id) {
                guard let current = pick else { return }

                let contents = await ChosenFileReader.shared.data(at: current.url)
                guard pick?.id == current.id, let contents else { return }

                data = contents
                name = current.url.lastPathComponent
            }
    }

    static func chromeContent(name: String) -> ListRowModel {
        ListRowModel(title: name.isEmpty ? #localized("options.noDictionarySelected") : name)
    }
}

struct DictionaryCorpusRow: View {
    @Binding var corpus: URL
    var identifierPrefix: String?

    var body: some View {
        LabeledContent(#localized("options.zstdTrainingCorpus")) {
            HStack(spacing: Dimensions.Layout.base) {
                Text(verbatim: corpus.lastPathComponent)
                    .foregroundStyle(corpus.path.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.middle)

                ImportButton(identifier: identifierPrefix.map { "\($0).choose" }) { url in
                    Bookmarks.shared.store(url)
                    corpus = url
                }
            }
        }
        .accessibilityIdentifier(identifierPrefix)
    }
}

enum MethodName: Int, CaseIterable, Identifiable {
    case copy = 0
    case deflate = 1
    case bzip2 = 2
    case lzma = 3
    case lzma2 = 4
    case delta = 5
    case bcjX86 = 6
    case ppc = 7
    case ia64 = 8
    case arm = 9
    case armt = 10
    case sparc = 11
    case arm64 = 12
    case riscv = 13
    case ppmd = 14

    var id: Int {
        rawValue
    }

    var titleKey: String {
        Self.titles[rawValue] ?? "options.sevenZipMethod.default"
    }

    var bcjKindValue: UInt64? {
        guard Self.bcjMethods.contains(self) else { return nil }

        return UInt64(rawValue - 2)
    }

    static let bcjMethods: [Self] = [.bcjX86, .ppc, .ia64, .arm, .armt, .sparc, .arm64, .riscv]

    private static let titles: [Int: String] = [
        0: "command.copy",
        1: "options.sevenZipMethod.deflate",
        2: "options.sevenZipMethod.bzip2",
        3: "options.sevenZipMethod.lzma",
        4: "options.sevenZipMethod.lzma2",
        5: "options.sevenZipMethod.delta",
        6: "options.sevenZipMethod.bcjX86",
        7: "options.sevenZipMethod.ppc",
        8: "options.sevenZipMethod.ia64",
        9: "options.sevenZipMethod.arm",
        10: "options.sevenZipMethod.armt",
        11: "options.sevenZipMethod.sparc",
        12: "options.sevenZipMethod.arm64",
        13: "options.sevenZipMethod.riscv",
        14: "options.sevenZipMethod.ppmd",
    ]
}

struct DecodeParameterRows: View {
    @Binding var options: StdKitDecompressionOptions
    var surface: StdKitDecodeSurface
    var identifierPrefix: String?

    var body: some View {
        if surface.contains(.window) {
            Stepper(value: $options.windowLength, in: 1_024 ... 1_073_741_824, step: 1_024) {
                ValueRow(Text(verbatim: #localized("options.decodeWindow"))) {
                    Text(verbatim: formattedWindow)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier(identifierPrefix.map { "\($0).decode.window" })
        }

        if surface.contains(.zstdDictionary) {
            DictionaryFileRow(
                data: $options.zstdDictionary,
                identifierPrefix: identifierPrefix.map { "\($0).decode.dictionary" },
            )
        }

        if surface.contains(.ppmdUnpackSize) {
            StepperField(
                title: #localized("options.ppmdUnpackSize"),
                value: $options.ppmdUnpackSize.defaulted(0),
                range: 0 ... 0xFFFF_FFFF,
                step: 4_096,
            ).accessibilityIdentifier(identifierPrefix.map { "\($0).decode.ppmdUnpackSize" })
        }

        if surface.contains(.deltaDistance) {
            StepperField(
                title: #localized("options.deltaDistance"),
                value: $options.deltaDistance.defaulted(1),
                range: 1 ... 256,
                step: 1,
            ).accessibilityIdentifier(identifierPrefix.map { "\($0).decode.deltaDistance" })
        }

        if surface.contains(.bcjKind) {
            Picker(#localized("options.bcjKind"), selection: $options.bcjKind.defaulted(0x04)) {
                ForEach(MethodName.bcjMethods) { method in
                    Text(#localized(method.titleKey)).tag(method.bcjKindValue ?? 0)
                }
            }
            .accessibilityIdentifier(identifierPrefix.map { "\($0).decode.bcjKind" })

            StepperField(
                title: #localized("options.bcjStartOffset"),
                value: $options.bcjStartOffset.defaulted(0),
                range: 0 ... 0xFFFF_FFFF,
                step: 1,
            ).accessibilityIdentifier(identifierPrefix.map { "\($0).decode.bcjStartOffset" })
        }

        if surface.contains(.bcj2Streams), options.bcj2 != nil {
            let bcj2 = Binding(
                get: { options.bcj2 ?? StdKitBcj2DecodingOptions() },
                set: { options.bcj2 = $0 },
            )
            DictionaryFileRow(
                data: bcj2.callStream,
                identifierPrefix: identifierPrefix.map { "\($0).decode.bcj2.call" },
                titleKey: "options.bcj2CallStream",
            )
            DictionaryFileRow(
                data: bcj2.jumpStream,
                identifierPrefix: identifierPrefix.map { "\($0).decode.bcj2.jump" },
                titleKey: "options.bcj2JumpStream",
            )
            DictionaryFileRow(
                data: bcj2.rcStream,
                identifierPrefix: identifierPrefix.map { "\($0).decode.bcj2.rc" },
                titleKey: "options.bcj2RCStream",
            )
            StepperField(
                title: #localized("options.bcj2UnpackedSize"),
                value: bcj2.unpackedSize,
                range: 0 ... 0xFFFF_FFFF_FFFF,
                step: 4_096,
            ).accessibilityIdentifier(identifierPrefix.map { "\($0).decode.bcj2.unpackedSize" })
        }
    }

    private var formattedWindow: String {
        Int64(clamping: options.windowLength).formatted(.number.locale(Formatting.presentationLocale))
    }
}

struct ExclusionOptionsEditor: View {
    @Binding var options: ArchiveOperationOptions
    var inheritedRuleCount: Int

    var body: some View {
        ExclusionRuleSheetHost(
            addTitleKey: "options.addExclusionRule",
            editTitleKey: "options.editExclusionRule",
            allowsFileType: false,
            rules: $options.additionalExclusions,
        ) { sheet in
            ExclusionOptionsEditorContent(
                options: $options,
                inheritedRuleCount: inheritedRuleCount,
                sheet: sheet,
            )
        }
    }
}

struct ExclusionOptionsEditorContent: View {
    @Binding var options: ArchiveOperationOptions
    var inheritedRuleCount: Int
    let sheet: ExclusionRuleSheetState

    var body: some View {
        Section {
            LabeledContent(#localized("options.inheritedFromSettings")) {
                Text(#localized("common.rulesCount", inheritedRuleCount))
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text(#localized("options.additionalExclusionsForThisRun"))
                    Spacer()
                    Button(#localized("settings.exclusions.add")) {
                        sheet.draftRule = Exclusions.Rule(name: "", pattern: "")
                        sheet.editingIndex = nil
                        sheet.isAddingRule = true
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("options.additionalExclusions.add")
                }

                ForEach($options.additionalExclusions) { $rule in
                    ExclusionRuleRow(
                        presentation: ExclusionRuleRowPresentation(rule: rule),
                        isEnabled: $rule.isEnabled,
                        handler: .edit {
                            var draft = rule
                            draft.target = .exclusion
                            sheet.draftRule = draft
                            sheet.editingIndex = options.additionalExclusions.firstIndex { $0.id == rule.id }
                            sheet.isAddingRule = true
                        },
                    )
                }
                .onDelete { indexSet in
                    options.additionalExclusions.remove(atOffsets: indexSet)
                }
            }
        } header: {
            Text(#localized("options.exclusions"))
        }
    }
}
