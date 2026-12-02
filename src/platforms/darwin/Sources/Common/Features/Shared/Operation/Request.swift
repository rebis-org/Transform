public import Backend
public import Foundation
import Macros

@MemberwiseInit
public struct ArchiveOperation: Sendable, Equatable {
    public let kind: OperationKind
    public let format: Format
    public let sources: [URL]
    public let destination: URL
    public let options: ArchiveOperationOptions
    public let execution: Execution
}

@MemberwiseInit
public struct Execution: Codable, Equatable, Sendable {
    var extractFileMode: UInt32
    var extractDirectoryMode: UInt32
    var symlinkPolicy: StdKitSymlinkPolicy
    var packageDescendantsPolicy: StdKitPackageDescendantsPolicy
    var duplicateNaming: StdKitDuplicateNaming

    public static func from(_ preferences: StdKitExecutionPreferences) -> Self {
        Self(
            extractFileMode: preferences.extractFileMode,
            extractDirectoryMode: preferences.extractDirectoryMode,
            symlinkPolicy: preferences.symlinkPolicy,
            packageDescendantsPolicy: preferences.packageDescendantsPolicy,
            duplicateNaming: preferences.duplicateNaming,
        )
    }

    public func applying(to preferences: StdKitExecutionPreferences) -> StdKitExecutionPreferences {
        var preferences = preferences
        preferences.extractFileMode = extractFileMode
        preferences.extractDirectoryMode = extractDirectoryMode
        preferences.symlinkPolicy = symlinkPolicy
        preferences.packageDescendantsPolicy = packageDescendantsPolicy
        preferences.duplicateNaming = duplicateNaming
        return preferences
    }
}

extension ArchiveOperation {
    private static func make(
        _ kind: OperationKind,
        format: Format,
        sources: [URL],
        destination: URL,
        options: ArchiveOperationOptions,
        execution: Execution,
    ) -> ArchiveOperation {
        ArchiveOperation(
            kind: kind,
            format: format,
            sources: sources,
            destination: destination,
            options: options,
            execution: execution,
        )
    }

    public static func archive(
        format: Format,
        sources: [URL],
        destination: URL,
        options: ArchiveOperationOptions,
        execution: Execution,
    ) -> ArchiveOperation {
        make(.archive, format: format, sources: sources, destination: destination, options: options, execution: execution)
    }

    public static func unarchive(
        format: Format,
        source: URL,
        destination: URL,
        options: ArchiveOperationOptions,
        execution: Execution,
    ) -> ArchiveOperation {
        make(.unarchive, format: format, sources: [source], destination: destination, options: options, execution: execution)
    }

    public static func compress(
        format: Format,
        source: URL,
        destination: URL,
        options: ArchiveOperationOptions,
        execution: Execution,
    ) -> ArchiveOperation {
        make(.compress, format: format, sources: [source], destination: destination, options: options, execution: execution)
    }

    public static func decompress(
        format: Format,
        source: URL,
        destination: URL,
        options: ArchiveOperationOptions,
        execution: Execution,
    ) -> ArchiveOperation {
        make(.decompress, format: format, sources: [source], destination: destination, options: options, execution: execution)
    }

    private func with(
        kind: OperationKind? = nil,
        sources: [URL]? = nil,
        options: ArchiveOperationOptions? = nil,
    ) -> ArchiveOperation {
        Self.make(
            kind ?? self.kind,
            format: format,
            sources: sources ?? self.sources,
            destination: destination,
            options: options ?? self.options,
            execution: execution,
        )
    }
}

@MemberwiseInit
public struct StdKitZdictTrainingOptions: Equatable, Sendable, Codable {
    public var corpus: URL
    public var sampleSize: UInt64
    public var dictionarySize: UInt64 = 0

    public static let blank = Self(
        corpus: URL(filePath: "", directoryHint: .notDirectory),
        sampleSize: 65_536,
    )
}

@MemberwiseInit
public struct ArchiveOperationOutput: Sendable, Equatable {
    public var destination: URL
    public var revealURLs: [URL]

    public var warnings: [String] = []

    public var dictionaryContentBytes: UInt64?
}

@MemberwiseInit
public struct ArchiveOperationOptions: Equatable, Sendable, Codable {
    public var zipStore: Bool = false

    public var zipDataDescriptor: Bool?
    public var flate: StdKitFlateCompressionOptions = .init()
    public var decompression: StdKitDecompressionOptions = .init()
    public var zipExtraction: StdKitZIPExtractionOptions = .init()
    public var tarExtraction: StdKitTARExtractionOptions = .init()
    public var encryption: StdKitEncryptionOptions?
    public var gzipMetadata: StdKitGzipMetadataOptions = .init()
    public var zstd: StdKitZstdCompressionOptions = .init()
    public var lzma: StdKitLzmaCompressionOptions = .init()
    public var xz: StdKitXZCompressionOptions = .init()
    public var bzip2: StdKitBzip2CompressionOptions = .init()
    public var lz4: StdKitLz4CompressionOptions = .init()
    public var brotli: StdKitBrotliCompressionOptions?
    public var sevenZip: StdKitSevenZipCompressionOptions = .init()
    public var rar: StdKitRARCompressionOptions?
    public var ppmd: StdKitPpmdCompressionOptions = .init()
    public var bcj: StdKitBcjCompressionOptions = .init()
    public var delta: StdKitDeltaCompressionOptions = .init()

    public var zstdDictionaryTraining: StdKitZdictTrainingOptions?

    public var volumeSize: UInt64?
    public var zipComment: String = ""
    public var usePlanningBound: Bool = true
    public var resourceLimit: UInt64 = 0
    public var inheritsQuarantine: Bool = true

    public var effectiveRules: [Exclusions.Rule] = []
    public var additionalExclusions: [Exclusions.Rule] = []

    public var skipsUnreadableEntries: Bool?

    public var allExclusionRules: [Exclusions.Rule] {
        effectiveRules + additionalExclusions
    }

    public var effectiveBrotli: StdKitBrotliCompressionOptions {
        get { brotli ?? .init() }
        set { brotli = newValue }
    }

    public var effectiveRAR: StdKitRARCompressionOptions {
        get { rar ?? .init() }
        set { rar = newValue }
    }
}

extension ArchiveOperationOptions {
    @MemberwiseInit
    public struct Inputs: Sendable, Equatable {
        public var resourceLimit: UInt64
        public var inheritsQuarantine: Bool

        @MainActor
        public init(_ settings: AppSettingsModel) {
            self.init(
                resourceLimit: settings.extractionResourceLimitEnabled ? settings.extractionResourceLimit : 0,
                inheritsQuarantine: settings.inheritsQuarantine,
            )
        }
    }

    public init(inputs: Inputs) {
        self.init(
            resourceLimit: inputs.resourceLimit,
            inheritsQuarantine: inputs.inheritsQuarantine,
        )
    }
}

extension ArchiveOperation {
    public var bookmarkedURLs: [URL] {
        sources + [WriteScope.directory(for: destination)]
    }

    public var sourceURL: URL? {
        sources.first
    }

    public var password: String? {
        let credential: String? = switch kind {
        case .unarchive:
            options.zipExtraction.password ?? options.encryption?.password

        case .archive:
            options.encryption?.password

        case .compress, .decompress:
            nil
        }
        return credential?.isEmpty == false ? credential : nil
    }

    public func strippingPassword() -> ArchiveOperation {
        guard kind == .archive || kind == .unarchive else { return self }

        var stripped = options
        stripped.zipExtraction.password = nil

        stripped.encryption?.password = ""
        return with(options: stripped)
    }

    public func restoringPassword(_ password: String) -> ArchiveOperation {
        guard !password.isEmpty, kind == .archive || kind == .unarchive else { return self }

        var restored = options
        if kind == .unarchive {
            restored.zipExtraction.password = password
        } else {
            var encryption = restored.encryption ?? StdKitEncryptionOptions()
            encryption.password = password
            restored.encryption = encryption
        }
        return with(options: restored)
    }
}

extension ArchiveOperation: Codable {
    private enum CodingKeys: String, CodingKey {
        case version = "version"
        case operation = "operation"
        case kind = "kind"
        case format = "format"
        case sources = "sources"
        case destination = "destination"
        case options = "options"
        case execution = "execution"
    }

    static let codingVersion = 3

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.codingVersion else {
            throw Self.corruptedPayload(decoder)
        }

        let payload = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .operation)
        guard let rawKind = try? payload.decode(String.self, forKey: .kind),
              let kind = OperationKind(rawValue: rawKind)
        else {
            throw Self.corruptedPayload(decoder)
        }

        let sources = try kind.limited(payload.decode([URL].self, forKey: .sources))
        guard !sources.isEmpty || kind == .archive else {
            throw Self.corruptedPayload(decoder)
        }

        self.kind = kind
        format = try payload.decode(Format.self, forKey: .format)
        self.sources = sources
        destination = try payload.decode(URL.self, forKey: .destination)
        options = try payload.decode(ArchiveOperationOptions.self, forKey: .options)
        execution = try payload.decode(Execution.self, forKey: .execution)
    }

    private static func corruptedPayload(_ decoder: any Decoder) -> DecodingError {
        DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "unrecognized ArchiveOperation payload",
            ),
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.codingVersion, forKey: .version)
        var payload = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .operation)
        try payload.encode(kind.rawValue, forKey: .kind)
        try payload.encode(format, forKey: .format)
        try payload.encode(sources, forKey: .sources)
        try payload.encode(destination, forKey: .destination)
        try payload.encode(options, forKey: .options)
        try payload.encode(execution, forKey: .execution)
    }
}
