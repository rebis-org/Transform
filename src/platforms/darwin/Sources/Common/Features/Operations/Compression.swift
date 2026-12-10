package import Backend
package import Shared
package import SwiftUI
import Design
import UniformTypeIdentifiers

package struct CompressionOptionsEditor: View {
    @Binding package var options: ArchiveOperationOptions
    package var format: Format?
    package var showsOperationOnlyOptions = true
    package var identifierPrefix: String?
    package var locksStoredParameters = false
    package var inheritedRuleCount: Int

    package init(
        options: Binding<ArchiveOperationOptions>,
        format: Format?,
        showsOperationOnlyOptions: Bool = true,
        identifierPrefix: String? = nil,
        locksStoredParameters: Bool = false,
        inheritedRuleCount: Int,
    ) {
        _options = options
        self.format = format
        self.showsOperationOnlyOptions = showsOperationOnlyOptions
        self.identifierPrefix = identifierPrefix
        self.locksStoredParameters = locksStoredParameters
        self.inheritedRuleCount = inheritedRuleCount
    }

    package var body: some View {
        if let format {
            if showsOperationOnlyOptions {
                passwordParameters(for: format)
            }

            codecParameters(for: format)
                .disabled(locksStoredParameters)
            containerParameters(for: format)
                .disabled(locksStoredParameters)
            splitParameters(for: format)
                .disabled(locksStoredParameters)
        }

        if showsOperationOnlyOptions {
            ExclusionOptionsEditor(options: $options, inheritedRuleCount: inheritedRuleCount)
        }
    }

    @ContentBuilder
    private func codecParameters(for format: Format) -> some View {
        if format.creationCodec == .flate {
            if format == .zip {
                parameters(
                    Self.deflate,
                    showRows: !options.zipStore,
                    leading: zipContainerRows,
                ) {
                    volumeSizeRow
                }
            } else {
                parameters(Self.deflate)
            }
            if format == .gzip || format == .tgz {
                gzipMetadata
            }
        }
        if format.creationCodec == .bzip2 {
            stepper(
                "options.bzip2BlockSize",
                id: "codec.bzip2.blockSize",
                value: $options.field(\.bzip2.blockSize),
                range: 100_000 ... 900_000,
                step: 100_000,
            )
        }
        if format.creationCodec == .lz4 {
            parameters(Self.lz4)
        }
        if format.creationCodec == .xz {
            parameters(Self.xz)
            parameters(Self.lzma)
        }
        if format.creationCodec == .zstd {
            zstdParameters
        }
        if format.creationCodec == .lzma || format.creationCodec == .lzma2 {
            parameters(Self.lzma)
        }
        if format.creationCodec == .brotli {
            stepper(
                "options.brotliQuality",
                id: "codec.brotli.quality",
                value: $options.effectiveBrotli.quality,
                range: 0 ... 11,
                step: 1,
            )
        }
        leafParameters(for: format)
    }

    @ContentBuilder
    private func leafParameters(for format: Format) -> some View {
        if format.creationCodec == .ppmd {
            ppmdParameters
        }
        if format.creationCodec == .bcj {
            parameters(Self.bcj)
        }
        if format.creationCodec == .delta {
            parameters(Self.delta)
        }
    }

    @ContentBuilder
    private func containerParameters(for format: Format) -> some View {
        if format == .sevenZip {
            parameters(Self.sevenZip)
        }
        if format == .rar {
            parameters(Self.rar) { rarRecoveryRow }
        }
    }

    @ContentBuilder private var zipContainerRows: some View {
        toggle("options.storeWithoutCompression", id: "codec.store", isOn: $options.field(\.zipStore))
        Toggle(
            #localized("options.zipDataDescriptor"),
            isOn: $options.field(\.zipDataDescriptor).defaulted(false),
        )
        .accessibilityIdentifier(accessibilityID("codec.zip.dataDescriptor"))
        ValueRow(Text(verbatim: #localized("options.gzipComment"))) {
            TextField("", text: $options.field(\.zipComment))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .fieldFocusRing()
                .accessibilityLabel(#localized("options.gzipComment"))
                .accessibilityIdentifier(accessibilityID("codec.comment"))
        }
    }

    @ContentBuilder
    private func splitParameters(for format: Format) -> some View {
        if format == .sevenZip || format == .rar || format == .tar || format == .wim {
            Section {
                volumeSizeRow
            }
        }
    }

    private var volumeSizeRow: some View {
        SettingsNumberRow(
            #localized("options.volumeSize"),
            value: Binding(
                get: { options.volumeSize ?? 0 },
                set: { options.volumeSize = $0 > 0 ? $0 : nil },
            ),
            format: .number,
            meaning: volumeSizeMeaning,
        )
        .accessibilityIdentifier(accessibilityID("codec.volumeSize"))
    }

    private var volumeSizeMeaning: Text {
        let bytes = options.volumeSize ?? 0
        return bytes == 0
            ? Text(#localized("options.volumeSize.off"))
            : Text(verbatim: Formatting.byteCount(bytes))
    }

    @ContentBuilder
    private func passwordParameters(for format: Format) -> some View {
        if format.supportsPassword {
            Section {
                PasswordSecureField(password: $options.password)
                    .accessibilityIdentifier(identifierPrefix.map { "\($0).encryption.password" })

                if options.encryption?.password.isEmpty == false {
                    if format == .zip {
                        Picker(
                            #localized("options.encryptionAlgorithm"),
                            selection: Binding(
                                get: { options.encryption?.algorithm ?? 0 },
                                set: { options.encryption?.algorithm = $0 },
                            ),
                        ) {
                            Text(#localized("options.encryptionAlgorithm.zipCrypto")).tag(UInt64(0))
                            ForEach(Self.aesStrengths.indices, id: \.self) { index in
                                Text(#localized("options.encryptionAlgorithm.aes", Self.aesStrengths[index].bits))
                                    .tag(Self.aesStrengths[index].value)
                            }
                        }
                        .accessibilityIdentifier(accessibilityID("codec.encryption.algorithm"))
                    } else {
                        LabeledContent(#localized("options.encryptionAlgorithm")) {
                            Text(#localized("options.encryptionAlgorithm.aes", 256))
                        }
                    }

                    stepper(
                        "options.kdfRoundsLimit",
                        id: "codec.encryption.kdfRoundsLimit",
                        value: $options.encryptionField(\.kdfRoundsLimit),
                        range: 0 ... 4_294_967_295,
                        step: StepperStep.count(in: 0 ... 4_294_967_295),
                    )
                    stepper(
                        "options.passwordLifetime",
                        id: "codec.encryption.passwordLifetime",
                        value: $options.encryptionField(\.passwordLifetime),
                        range: 0 ... 4_294_967_295,
                        step: StepperStep.count(in: 0 ... 4_294_967_295),
                    )
                }
            } header: {
                Text(#localized("options.passwordParameters"))
            }
            .accessibilityIdentifier(accessibilityID("codec.passwordParameters"))
        }
    }

    private var zstdParameters: some View {
        parameters(Self.zstd, leading: zstdLeading)
    }

    @ContentBuilder private var zstdLeading: some View {
        seekableFramesToggle
        if options.zstd.seekableFrameSize != nil {
            OptionalStepperField(
                title: #localized("options.zstdSeekableFrameSize"),
                value: $options.field(\.zstd.seekableFrameSize),
                fallback: 1_048_576,
                range: 1_024 ... 67_108_864,
                step: 65_536,
            )
            .accessibilityIdentifier(accessibilityID("codec.zstd.seekableFrameSize"))
        } else {
            stepper(
                "options.zstdWindow",
                id: "codec.zstd.window",
                value: $options.field(\.zstd.window),
                range: 1_024 ... 1_073_741_824,
                step: 1_024,
            )
            if options.zstdDictionaryTraining == nil {
                DictionaryFileRow(
                    data: $options.field(\.zstd.dictionary),
                    identifierPrefix: identifierPrefix.map { "\($0).codec.dictionary" },
                )
            }
            Toggle(
                #localized("options.zstdTrainDictionary"),
                isOn: Binding(
                    get: { options.zstdDictionaryTraining != nil },
                    set: { options.zstdDictionaryTraining = $0 ? StdKitZdictTrainingOptions.blank : nil },
                ),
            )
            .accessibilityIdentifier(accessibilityID("codec.zstd.trainDictionary"))

            if options.zstdDictionaryTraining != nil {
                DictionaryCorpusRow(
                    corpus: $options.training.corpus,
                    identifierPrefix: identifierPrefix.map { "\($0).codec.training.corpus" },
                )
                StepperField(
                    title: #localized("options.zstdSampleSize"),
                    value: $options.training.sampleSize,
                    range: 1 ... 0xFFFF_FFFF,
                    step: 4_096,
                ).accessibilityIdentifier(accessibilityID("codec.zstd.sampleSize"))
                StepperField(
                    title: #localized("options.zstdDictionarySizeCap"),
                    value: $options.training.dictionarySize,
                    range: 0 ... 0xFFFF_FFFF,
                    step: 4_096,
                ).accessibilityIdentifier(accessibilityID("codec.zstd.dictionarySize"))
                Text(#localized("options.zstdTrainingMeaning"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle(
                #localized("options.zstdEntropy"),
                isOn: $options.field(\.zstd.entropy).defaulted(false),
            )
            .accessibilityIdentifier(accessibilityID("codec.zstd.entropy"))

            Picker(
                #localized("options.strategy"),
                selection: $options.field(\.zstd.strategy).defaulted(.lazy2),
            ) {
                ForEach(Self.zstdStrategies) { choice in
                    choice.label.tag(choice.value)
                }
            }
            .accessibilityIdentifier(accessibilityID("codec.zstd.strategy"))
        }
    }

    private var seekableFramesToggle: some View {
        Toggle(
            #localized("options.zstdSeekableFrames"),
            isOn: Binding(
                get: { options.zstd.seekableFrameSize != nil },
                set: { options.zstd.seekableFrameSize = $0 ? 1_048_576 : nil },
            ),
        )
        .accessibilityIdentifier(accessibilityID("codec.zstd.seekableFrames"))
    }

    private var gzipMetadata: some View {
        parameters(
            Self.gzip,
            leading: DictionaryFileRow(
                data: $options.field(\.gzipMetadata.extra),
                identifierPrefix: identifierPrefix.map { "\($0).codec.gzip.extra" },
                titleKey: "options.gzipExtra",
            ),
        )
    }

    private var ppmdParameters: some View {
        Section {
            stepper(
                "options.ppmdOrder",
                id: "codec.ppmd.order",
                value: $options.field(\.ppmd.order),
                range: StdKitPpmdCompressionOptions.orderRange,
                step: 1,
            )
            SettingsNumberRow(
                #localized("options.ppmdMemory"),
                value: $options.field(\.ppmd.memory),
                format: .number,
                meaning: Text(verbatim: Formatting.byteCount(options.ppmd.memory)),
            )
            .accessibilityIdentifier(accessibilityID("codec.ppmd.memory"))
        } header: {
            Text(#localized("options.ppmdParameters"))
        }
        .accessibilityIdentifier(accessibilityID("codec.ppmd"))
    }

    private var rarRecoveryRow: some View {
        SettingsNumberRow(
            #localized("options.rarRecoveryPercent"),
            value: $options.effectiveRAR.recoveryPercent,
            format: .number,
            meaning: Text(verbatim: "‰"),
        )
        .accessibilityIdentifier(accessibilityID("codec.rar.recoveryPercent"))
    }

    private func parameters(
        _ section: SectionSpec,
        showRows: Bool = true,
        leading: some View = EmptyView(),
        @ContentBuilder trailing: () -> some View = { EmptyView() },
    ) -> some View {
        Section {
            leading
            if showRows {
                ForEach(section.rows.filter { $0.visible(options) }) { row in
                    control(row)
                }
            }
            trailing()
        } header: {
            Text(#localized(section.labelKey))
        }
        .accessibilityIdentifier(accessibilityID(section.identifier))
    }

    @ContentBuilder
    private func control(_ row: Row) -> some View {
        switch row.control {
        case let .stepper(range, step, keyPath):
            StepperField(
                title: #localized(row.titleKey),
                value: $options.field(keyPath),
                range: range,
                step: step,
            ).accessibilityIdentifier(accessibilityID(row.identifier))

        case let .optionalStepper(fallback, range, step, keyPath):
            OptionalStepperField(
                title: #localized(row.titleKey),
                value: $options.field(keyPath),
                fallback: fallback,
                range: range,
                step: step,
            ).accessibilityIdentifier(accessibilityID(row.identifier))

        case let .toggle(keyPath):
            Toggle(#localized(row.titleKey), isOn: $options.field(keyPath))
                .accessibilityIdentifier(accessibilityID(row.identifier))

        case let .text(keyPath):
            ValueRow(Text(verbatim: #localized(row.titleKey))) {
                TextField("", text: $options.field(keyPath))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .fieldFocusRing()
                    .accessibilityLabel(#localized(row.titleKey))
                    .accessibilityIdentifier(accessibilityID(row.identifier))
            }

        case let .menu(choices, get, set):
            Picker(
                #localized(row.titleKey),
                selection: Binding(
                    get: { get(options) },
                    set: { set(&options, $0) },
                ),
            ) {
                ForEach(choices) { choice in
                    choice.label.tag(choice.value)
                }
            }
            .accessibilityIdentifier(accessibilityID(row.identifier))
        }
    }

    private func stepper(
        _ key: String,
        id: String,
        value: Binding<UInt64>,
        range: ClosedRange<UInt64>,
        step: Int,
    ) -> some View {
        StepperField(title: #localized(key), value: value, range: range, step: step)
            .accessibilityIdentifier(accessibilityID(id))
    }

    private func toggle(_ key: String, id: String, isOn: Binding<Bool>) -> some View {
        Toggle(#localized(key), isOn: isOn)
            .accessibilityIdentifier(accessibilityID(id))
    }
}

extension CompressionOptionsEditor {
    func accessibilityID(_ row: String) -> String? {
        identifierPrefix.map { "\($0).\(row)" }
    }
}

private enum Tables {
    fileprivate static let deflate: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.deflateParameters",
            identifier: "codec.deflate",
            rows: [
                .stepper("options.good", "codec.deflate.good", 1 ... 32, 1, \.flate.good),
                .stepper("options.nice", "codec.deflate.nice", 8 ... 258, 1, \.flate.nice),
                .stepper("options.lazy", "codec.deflate.lazy", 0 ... 8, 1, \.flate.lazy),
                .stepper("options.chain", "codec.deflate.chain", 4 ... 128, 1, \.flate.chain),
                .stepper("options.optimal", "codec.deflate.optimal", 0 ... 1, 1, \.flate.optimal),
                .menu(
                    "options.strategy",
                    "codec.deflate.strategy",
                    CompressionOptionsEditor.deflateStrategies,
                    { $0.flate.strategy?.rawValue ?? StdKitDeflateStrategy.fixed.rawValue },
                    { $0.flate.strategy = StdKitDeflateStrategy(rawValue: $1) },
                ),
            ],
        )

    fileprivate static let lzma: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.lzmaParameters",
            identifier: "codec.lzma",
            rows: [
                .stepper("options.lzmaDictionary", "codec.lzma.dictionary", 4_096 ... 67_108_864, 1_024, \.lzma.dictionary),
                .stepper("options.lzmaMatchFinderDepth", "codec.lzma.matchFinderDepth", 0 ... 512, 1, \.lzma.matchFinderDepth),
                .stepper("options.lazy", "codec.lzma.lazy", 0 ... 256, 1, \.lzma.lazy),
                .stepper("options.lzmaNiceLen", "codec.lzma.niceLen", 0 ... 273, 1, \.lzma.niceLen),
                .stepper("options.lzmaMatchFinder", "codec.lzma.matchFinder", 0 ... 2, 1, \.lzma.matchFinder),
            ],
        )

    fileprivate static let gzip: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.gzipMetadata",
            identifier: "codec.gzip.metadata",
            rows: [
                .text("common.name", "codec.gzip.name", \.gzipMetadata.name),
                .text("options.gzipComment", "codec.gzip.comment", \.gzipMetadata.comment),
                .stepper("options.gzipModificationTime", "codec.gzip.modificationTime", 0 ... 4_294_967_295, 60, \.gzipMetadata.modificationTime),
                .stepper("options.gzipExtraFlags", "codec.gzip.extraFlags", 0 ... 255, 1, \.gzipMetadata.extraFlags),
                .stepper("options.gzipOperatingSystem", "codec.gzip.operatingSystem", 0 ... 255, 1, \.gzipMetadata.operatingSystem),
                .stepper("options.gzipText", "codec.gzip.text", 0 ... 1, 1, \.gzipMetadata.text),
                .stepper("options.gzipHeaderCRC", "codec.gzip.headerCRC", 0 ... 1, 1, \.gzipMetadata.headerCRC),
            ],
        )

    fileprivate static let zstd: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.zstdParameters",
            identifier: "codec.zstd.parameters",
            rows: [
                .stepper("options.zstdHashBits", "codec.zstd.hashBits", 0 ... 30, 1, \.zstd.hashBits),
                .stepper("options.zstdMaxChain", "codec.zstd.maxChain", 0 ... 1_048_576, 1, \.zstd.maxChain),
                .stepper("options.zstdNiceLen", "codec.zstd.niceLen", 0 ... 999, 1, \.zstd.niceLen),
                .stepper("options.zstdSearchWindow", "codec.zstd.searchWindow", 0 ... 4_294_967_295, StepperStep.count(in: 0 ... 4_294_967_295), \.zstd.searchWindow),
                .stepper("options.lazy", "codec.zstd.lazy", 0 ... 3, 1, \.zstd.lazy),
                .stepper("options.zstdSkipInteriorInsert", "codec.zstd.skipInteriorInsert", 0 ... 1, 1, \.zstd.skipInteriorInsert),
                .stepper("options.zstdDoubleHash", "codec.zstd.doubleHash", 0 ... 1, 1, \.zstd.doubleHash),
                .stepper("options.zstdRowMatch", "codec.zstd.rowMatch", 0 ... 1, 1, \.zstd.rowMatch),
            ],
        )

    fileprivate static let lz4: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.lz4Parameters",
            identifier: "codec.lz4",
            rows: [
                .menu(
                    "options.lz4BlockSize",
                    "codec.lz4.blockSize",
                    StdKitLz4CompressionOptions.blockSizes.map { .literal($0, "\($0 / 1_024) KB") },
                    { $0.lz4.blockSize },
                    { $0.lz4.blockSize = $1 },
                ),
                .toggle("options.lz4BlockChecksum", "codec.lz4.blockChecksum", \.lz4.blockChecksum),
                .toggle("options.lz4ContentChecksum", "codec.lz4.contentChecksum", \.lz4.contentChecksum),
                .stepper("options.lz4Acceleration", "codec.lz4.acceleration", 1 ... 64, 1, \.lz4.acceleration),
                .stepper("options.lz4SearchDepth", "codec.lz4.searchDepth", 0 ... 65_535, 1, \.lz4.searchDepth),
            ],
        )

    fileprivate static let xz: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.xzParameters",
            identifier: "codec.xz",
            rows: [
                .stepper("options.xzCheck", "codec.xz.check", 0 ... 10, 1, \.xz.check),
                .menu(
                    "options.xzFilter",
                    "codec.xz.filters",
                    [.key(0, "options.xzFilter.none")]
                        + StdKitXZFilter.allCases.map { .key($0.rawValue, "options.xzFilter.\($0)") },
                    { $0.xz.filters },
                    { $0.xz.filters = $1 },
                ),
                .optionalStepper(
                    "options.deltaDistance",
                    "codec.xz.deltaDistance",
                    .init(fallback: 1, range: 1 ... 256, step: StepperStep.count(in: 1 ... 256)),
                    \.xz.deltaDistance,
                ) { $0.xz.filters == StdKitXZFilter.delta.rawValue },
                .optionalStepper(
                    "options.xzBlockSize",
                    "codec.xz.blockSize",
                    .init(fallback: 0, range: 0 ... 1_073_741_824, step: 4_096),
                    \.xz.blockSize,
                ),
            ],
        )

    fileprivate static let bcj: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.bcjParameters",
            identifier: "codec.bcj",
            rows: [
                .menu(
                    "options.bcjKind",
                    "codec.bcj.kind",
                    BCJKind.allCases.map { .key($0.rawValue, $0.titleKey) },
                    { $0.bcj.kind },
                    { $0.bcj.kind = $1 },
                ),
                .stepper("options.bcjStartOffset", "codec.bcj.startOffset", 0 ... 0xFFFF_FFFF, StepperStep.count(in: 0 ... 0xFFFF_FFFF), \.bcj.startOffset),
            ],
        )

    fileprivate static let delta: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.deltaParameters",
            identifier: "codec.delta",
            rows: [
                .stepper("options.deltaDistance", "codec.delta.distance", 1 ... 256, StepperStep.count(in: 1 ... 256), \.delta.distance),
            ],
        )

    fileprivate static let sevenZip: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.sevenZipParameters",
            identifier: "codec.sevenZip",
            rows: [
                .menu(
                    "common.method",
                    "codec.sevenZip.method",
                    MethodName.allCases.map { .key(UInt64($0.rawValue), $0.titleKey) },
                    { UInt64($0.sevenZip.method ?? 4) },
                    { $0.sevenZip.method = Int($1) },
                ),
                .menu(
                    "options.headerEncoding",
                    "codec.sevenZip.headerEncode",
                    [
                        .key(0, "options.headerEncoding.plain"),
                        .key(1, "options.headerEncoding.compress"),
                        .key(2, "options.headerEncoding.encrypt"),
                    ],
                    { $0.sevenZip.headerEncode ?? 0 },
                    { $0.sevenZip.headerEncode = $1 == 0 ? nil : $1 },
                ),
            ],
        )

    fileprivate static let rar: CompressionOptionsEditor.SectionSpec =
        .init(
            labelKey: "options.rarParameters",
            identifier: "codec.rar",
            rows: [
                .menu(
                    "common.method",
                    "codec.rar.method",
                    [.key(StdKitRARCompressionOptions.storeMethod, "options.rarMethod.store")]
                        + CompressionOptionsEditor.rarLevelKeys.enumerated().map { index, key in
                            .key(UInt64(index + 1), key)
                        },
                    { $0.effectiveRAR.method },
                    { $0.effectiveRAR.method = $1 },
                ),
                .toggle("options.headerEncryption", "codec.rar.encryptHeaders", \.effectiveRAR.encryptHeaders),
            ],
        )
}

extension CompressionOptionsEditor {
    fileprivate static let deflate: SectionSpec = Tables.deflate
    fileprivate static let lzma: SectionSpec = Tables.lzma
    fileprivate static let gzip: SectionSpec = Tables.gzip
    fileprivate static let zstd: SectionSpec = Tables.zstd
    fileprivate static let lz4: SectionSpec = Tables.lz4
    fileprivate static let xz: SectionSpec = Tables.xz
    fileprivate static let bcj: SectionSpec = Tables.bcj
    fileprivate static let delta: SectionSpec = Tables.delta
    fileprivate static let sevenZip: SectionSpec = Tables.sevenZip
    fileprivate static let rar: SectionSpec = Tables.rar

    nonisolated fileprivate struct Choice: Identifiable, Sendable {
        let value: UInt64
        let titleKey: String?
        let literal: String?

        var id: UInt64 {
            value
        }

        var label: Text {
            if let titleKey {
                Text(#localized(titleKey))
            } else {
                Text(verbatim: literal ?? "")
            }
        }

        static func key(_ value: UInt64, _ titleKey: String) -> Self {
            Self(value: value, titleKey: titleKey, literal: nil)
        }

        static func literal(_ value: UInt64, _ literal: String) -> Self {
            Self(value: value, titleKey: nil, literal: literal)
        }
    }

    nonisolated fileprivate struct Row: Identifiable, @unchecked Sendable {
        struct OptionalTuning: Sendable {
            let fallback: UInt64
            let range: ClosedRange<UInt64>
            let step: Int
        }

        enum Control {
            case stepper(range: ClosedRange<UInt64>, step: Int, value: WritableKeyPath<ArchiveOperationOptions, UInt64>)
            case optionalStepper(fallback: UInt64, range: ClosedRange<UInt64>, step: Int, value: WritableKeyPath<ArchiveOperationOptions, UInt64?>)
            case toggle(value: WritableKeyPath<ArchiveOperationOptions, Bool>)
            case text(value: WritableKeyPath<ArchiveOperationOptions, String>)
            case menu(
                choices: [Choice],
                get: @Sendable (ArchiveOperationOptions) -> UInt64,
                set: @Sendable (inout ArchiveOperationOptions, UInt64) -> Void,
            )
        }

        let titleKey: String
        let identifier: String
        let visible: @Sendable (ArchiveOperationOptions) -> Bool
        let control: Control

        var id: String {
            identifier
        }

        static func stepper(
            _ titleKey: String,
            _ identifier: String,
            _ range: ClosedRange<UInt64>,
            _ step: Int,
            _ value: WritableKeyPath<ArchiveOperationOptions, UInt64>,
            visible: @escaping @Sendable (ArchiveOperationOptions) -> Bool = { _ in true },
        ) -> Self {
            Self(
                titleKey: titleKey,
                identifier: identifier,
                visible: visible,
                control: .stepper(range: range, step: step, value: value),
            )
        }

        static func optionalStepper(
            _ titleKey: String,
            _ identifier: String,
            _ tuning: OptionalTuning,
            _ keyPath: WritableKeyPath<ArchiveOperationOptions, UInt64?>,
            visible: @escaping @Sendable (ArchiveOperationOptions) -> Bool = { _ in true },
        ) -> Self {
            Self(
                titleKey: titleKey,
                identifier: identifier,
                visible: visible,
                control: .optionalStepper(
                    fallback: tuning.fallback,
                    range: tuning.range,
                    step: tuning.step,
                    value: keyPath,
                ),
            )
        }

        static func toggle(
            _ titleKey: String,
            _ identifier: String,
            _ value: WritableKeyPath<ArchiveOperationOptions, Bool>,
        ) -> Self {
            Self(
                titleKey: titleKey,
                identifier: identifier,
                visible: { _ in true },
                control: .toggle(value: value),
            )
        }

        static func text(
            _ titleKey: String,
            _ identifier: String,
            _ value: WritableKeyPath<ArchiveOperationOptions, String>,
        ) -> Self {
            Self(
                titleKey: titleKey,
                identifier: identifier,
                visible: { _ in true },
                control: .text(value: value),
            )
        }

        static func menu(
            _ titleKey: String,
            _ identifier: String,
            _ choices: [Choice],
            _ get: @escaping @Sendable (ArchiveOperationOptions) -> UInt64,
            _ set: @escaping @Sendable (inout ArchiveOperationOptions, UInt64) -> Void,
        ) -> Self {
            Self(
                titleKey: titleKey,
                identifier: identifier,
                visible: { _ in true },
                control: .menu(choices: choices, get: get, set: set),
            )
        }
    }

    nonisolated fileprivate struct SectionSpec: Sendable {
        let labelKey: String
        let identifier: String
        let rows: [Row]
    }

    nonisolated fileprivate static var deflateStrategies: [Choice] {
        [
            .key(StdKitDeflateStrategy.stored.rawValue, "options.deflateStrategy.stored"),
            .key(StdKitDeflateStrategy.fixed.rawValue, "options.deflateStrategy.fixed"),
            .key(StdKitDeflateStrategy.huffmanOnly.rawValue, "options.deflateStrategy.huffmanOnly"),
            .key(StdKitDeflateStrategy.rle.rawValue, "options.deflateStrategy.rle"),
        ]
    }

    nonisolated fileprivate static var zstdStrategies: [Choice] {
        [
            .key(StdKitZstdStrategy.greedy.rawValue, "options.zstdStrategy.greedy"),
            .key(StdKitZstdStrategy.lazy2.rawValue, "options.zstdStrategy.lazy2"),
            .key(StdKitZstdStrategy.optimal.rawValue, "options.zstdStrategy.optimal"),
        ]
    }

    nonisolated fileprivate static var rarLevelKeys: [String] {
        [
            "options.rarMethod.fastest",
            "options.rarMethod.fast",
            "options.rarMethod.normal",
            "options.rarMethod.good",
            "options.rarMethod.best",
        ]
    }

    nonisolated fileprivate static var aesStrengths: [(bits: Int, value: UInt64)] {
        [(128, 1), (192, 2), (256, 3)]
    }
}
