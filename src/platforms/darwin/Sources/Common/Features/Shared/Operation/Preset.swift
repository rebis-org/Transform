public import Backend
public import Foundation
import Macros

public enum ConfigurationKind: String, Codable, Equatable, Sendable {
    case prefab = "prefab"
    case preset = "preset"
}

@MemberwiseInit
public struct ArchivePreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = .init()
    public var name: String

    public var kind: ConfigurationKind = .prefab
    public var format: Format
    public var store: Bool = false
    public var flate: StdKitFlateCompressionOptions = .init()
    public var gzipMetadata: StdKitGzipMetadataOptions = .init()
    public var zstd: StdKitZstdCompressionOptions = .init()
    public var lzma: StdKitLzmaCompressionOptions = .init()
    public var xz: StdKitXZCompressionOptions = .init()
    public var bzip2: StdKitBzip2CompressionOptions = .init()
    public var lz4: StdKitLz4CompressionOptions = .init()
    public var brotli: StdKitBrotliCompressionOptions?
    public var sevenZip: StdKitSevenZipCompressionOptions = .init()
    public var rar: StdKitRARCompressionOptions?
    public var dataDescriptor: Bool?
    public var comment: String = ""
    public var isDefault: Bool = false
}

@MemberwiseInit
public struct ExtractPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = .init()
    public var name: String
    public var kind: ConfigurationKind = .prefab
    public var stripComponents: UInt64 = 0
    public var allowBackslashes: Bool = false
    public var excludeEmptyDirectories: Bool = false
    public var ignoreModes: Bool = false
    public var symlinkPolicy: StdKitSymlinkPolicy = .reject
    public var packageDescendants: Bool = false
    public var duplicateNaming: StdKitDuplicateNaming = .appendCounter
    public var fileMode: UInt16 = 0o644
    public var directoryMode: UInt16 = 0o755
    public var isDefault: Bool = false
}

public protocol OperationPreset: Identifiable, Sendable where ID == UUID {
    var isDefault: Bool { get set }
}

extension ArchivePreset: OperationPreset {}
extension ExtractPreset: OperationPreset {}

public enum PresetCollection {
    public static func normalized<Preset: OperationPreset>(_ presets: [Preset]) -> [Preset] {
        guard let first = presets.first else { return [] }

        let defaultID = presets.first(where: \.isDefault)?.id ?? first.id
        return presets.map { preset in
            var preset = preset
            preset.isDefault = preset.id == defaultID
            return preset
        }
    }
}

public enum OperationSelection: Codable, Equatable, Sendable {
    case custom
    case configuration(UUID)

    public var configurationID: UUID? {
        if case let .configuration(id) = self { return id }
        return nil
    }
}

public protocol OperationSheetMemory: Codable, Equatable, Sendable {
    associatedtype Parameter: OperationPreset

    var selection: OperationSelection { get set }

    var parameters: Parameter? { get set }
}

@MemberwiseInit
public struct ArchiveSheetMemory: OperationSheetMemory {
    public var selection: OperationSelection = .custom
    public var parameters: ArchivePreset?
}

@MemberwiseInit
public struct ExtractSheetMemory: OperationSheetMemory {
    public var selection: OperationSelection = .custom
    public var parameters: ExtractPreset?
}

@MemberwiseInit
public struct OperationResolution: Equatable, Sendable {
    public var selection: OperationSelection
    public var format: Format?
    public var options: ArchiveOperationOptions
}

public enum OperationPresetProjection {
    private struct ArchiveField {
        let apply: (ArchivePreset, inout ArchiveOperationOptions) -> Void
        let capture: (ArchiveOperationOptions, inout ArchivePreset) -> Void
        let equal: (ArchivePreset, ArchiveOperationOptions) -> Bool

        static func make<Value: Equatable>(
            _ preset: WritableKeyPath<ArchivePreset, Value>,
            _ options: WritableKeyPath<ArchiveOperationOptions, Value>,
        ) -> Self {
            Self(
                apply: { presetValue, optionsValue in optionsValue[keyPath: options] = presetValue[keyPath: preset] },
                capture: { optionsValue, presetValue in presetValue[keyPath: preset] = optionsValue[keyPath: options] },
                equal: { presetValue, optionsValue in presetValue[keyPath: preset] == optionsValue[keyPath: options] },
            )
        }
    }

    private static var archiveFields: [ArchiveField] {
        [
            .make(\.store, \.zipStore),
            .make(\.dataDescriptor, \.zipDataDescriptor),
            .make(\.flate, \.flate),
            .make(\.gzipMetadata, \.gzipMetadata),
            .make(\.zstd, \.zstd),
            .make(\.lzma, \.lzma),
            .make(\.xz, \.xz),
            .make(\.bzip2, \.bzip2),
            .make(\.lz4, \.lz4),
            .make(\.brotli, \.brotli),
            .make(\.sevenZip, \.sevenZip),
            .make(\.rar, \.rar),
            .make(\.comment, \.zipComment),
        ]
    }

    public static func apply(_ preset: ArchivePreset, to options: inout ArchiveOperationOptions) {
        for field in archiveFields {
            field.apply(preset, &options)
        }
    }

    public static func capture(_ options: ArchiveOperationOptions, into preset: inout ArchivePreset) {
        for field in archiveFields {
            field.capture(options, &preset)
        }
    }

    public static func matches(_ preset: ArchivePreset, options: ArchiveOperationOptions, format: Format?) -> Bool {
        preset.format == format && archiveFields.allSatisfy { $0.equal(preset, options) }
    }

    public static func matches(_ preset: ExtractPreset, options: ArchiveOperationOptions) -> Bool {
        preset.allowBackslashes == options.zipExtraction.allowBackslashes
            && preset.stripComponents == max(
                options.zipExtraction.stripComponents,
                options.tarExtraction.stripComponents,
            )
            && preset.excludeEmptyDirectories == options.tarExtraction.excludeEmptyDirectories
            && preset.ignoreModes == options.tarExtraction.ignoreModes
    }

    public static func apply(_ preset: ExtractPreset, to options: inout ArchiveOperationOptions) {
        options.zipExtraction.stripComponents = preset.stripComponents
        options.zipExtraction.allowBackslashes = preset.allowBackslashes
        options.tarExtraction.stripComponents = preset.stripComponents
        options.tarExtraction.excludeEmptyDirectories = preset.excludeEmptyDirectories
        options.tarExtraction.ignoreModes = preset.ignoreModes
    }

    public static func resolution(
        _ memory: ArchiveSheetMemory,
        configurations: [ArchivePreset],
        explicitDefaultID: UUID?,
        base: ArchiveOperationOptions,
        defaultFormat: Format,
    ) -> OperationResolution {
        if let configuration = selected(
            configurations,
            explicitDefaultID: explicitDefaultID,
            rememberedID: memory.selection.configurationID,
        ) {
            return resolving(configuration.id, configuration, base)
        }
        guard let custom = memory.parameters else {
            return OperationResolution(selection: .custom, format: defaultFormat, options: base)
        }

        return OperationResolution(selection: .custom, format: custom.format, options: applying(custom, to: base))
    }

    public static func resolution(
        _ memory: ExtractSheetMemory,
        configurations: [ExtractPreset],
        explicitDefaultID: UUID?,
        base: ArchiveOperationOptions,
    ) -> OperationResolution {
        if let configuration = selected(
            configurations,
            explicitDefaultID: explicitDefaultID,
            rememberedID: memory.selection.configurationID,
        ) {
            return resolving(configuration.id, configuration, base)
        }
        guard let custom = memory.parameters else {
            return OperationResolution(selection: .custom, format: nil, options: base)
        }

        var options = applying(custom, to: base)
        options.zipExtraction.stripComponents = 0
        options.tarExtraction.stripComponents = 0
        return OperationResolution(selection: .custom, format: nil, options: options)
    }

    public static func snapshot(
        _ options: ArchiveOperationOptions,
        format: Format,
        reusing previous: ArchivePreset?,
    ) -> ArchivePreset {
        var preset = previous ?? ArchivePreset(name: "", format: format)
        preset.format = format
        capture(options, into: &preset)
        return preset
    }

    public static func snapshot(
        _ options: ArchiveOperationOptions,
        execution: StdKitExecutionPreferences,
        reusing previous: ExtractPreset?,
    ) -> ExtractPreset {
        var preset = previous ?? ExtractPreset(name: "")
        preset.stripComponents = 0
        preset.allowBackslashes = options.zipExtraction.allowBackslashes
        preset.excludeEmptyDirectories = options.tarExtraction.excludeEmptyDirectories
        preset.ignoreModes = options.tarExtraction.ignoreModes
        preset.symlinkPolicy = execution.symlinkPolicy
        preset.packageDescendants = execution.packageDescendantsPolicy == .include
        preset.duplicateNaming = execution.duplicateNaming
        preset.fileMode = UInt16(clamping: execution.extractFileMode)
        preset.directoryMode = UInt16(clamping: execution.extractDirectoryMode)
        return preset
    }

    private static func applying(
        _ preset: ArchivePreset,
        to base: ArchiveOperationOptions,
    ) -> ArchiveOperationOptions {
        var options = base
        apply(preset, to: &options)
        return options
    }

    private static func applying(
        _ preset: ExtractPreset,
        to base: ArchiveOperationOptions,
    ) -> ArchiveOperationOptions {
        var options = base
        apply(preset, to: &options)
        return options
    }

    private static func selected<Configuration: Identifiable>(
        _ configurations: [Configuration],
        explicitDefaultID: UUID?,
        rememberedID: UUID?,
    ) -> Configuration? where Configuration.ID == UUID {
        if let id = explicitDefaultID, let configuration = configurations.first(where: { $0.id == id }) {
            return configuration
        }
        guard let id = rememberedID else { return nil }

        return configurations.first { $0.id == id }
    }

    private static func resolving(
        _ id: UUID,
        _ configuration: ArchivePreset,
        _ base: ArchiveOperationOptions,
    ) -> OperationResolution {
        OperationResolution(
            selection: .configuration(id),
            format: configuration.format,
            options: applying(configuration, to: base),
        )
    }

    private static func resolving(
        _ id: UUID,
        _ configuration: ExtractPreset,
        _ base: ArchiveOperationOptions,
    ) -> OperationResolution {
        OperationResolution(
            selection: .configuration(id),
            format: nil,
            options: applying(configuration, to: base),
        )
    }

    public static func execution(
        for preset: ExtractPreset,
        base: StdKitExecutionPreferences,
    ) -> StdKitExecutionPreferences {
        var execution = base
        execution.extractFileMode = UInt32(preset.fileMode)
        execution.extractDirectoryMode = UInt32(preset.directoryMode)
        execution.symlinkPolicy = preset.symlinkPolicy
        execution.packageDescendantsPolicy = preset.packageDescendants ? .include : .skip
        execution.duplicateNaming = preset.duplicateNaming
        return execution
    }
}
