public import Foundation
internal import kernel
import Library
import Substrate

private struct ArchiveWrite {
    static let maximumCommentBytes = 65_535

    var profile: StdKitID
    var entries: [StdKitArchiveEntry]
    var method: UInt64?
    var dataDescriptor: Bool = false
    var encryption: StdKitEncryptionOptions?
    var header: StdKitParameterSpec?
    var recoveryPercent: UInt64 = 0
    var comment: String = ""
    var planningBound: Bool = true
    var resourceLimit: UInt64 = 0
    var volumeSize: UInt64 = 0
    var context: String
}

extension StdKitClient {
    private func write(_ request: ArchiveWrite, execution: StdKitExecutionPreferences) throws -> [Data] {
        var plan = Self.archivePlan(
            profile: request.profile,
            entries: request.entries,
            method: request.method,
            dataDescriptor: request.dataDescriptor,
            comment: request.comment,
            planningBound: request.planningBound,
            resourceLimit: request.resourceLimit,
        )
        try plan.appendEncryption(request.encryption)
        if let header = request.header {
            plan.params.append(header)
        }
        if request.recoveryPercent > 0 {
            plan.params.append(StdKitParameterSpec.rarRecoveryParam(request.recoveryPercent))
        }
        if request.volumeSize > 0 {
            plan.params.append(StdKitParameterSpec.archiveVolumeSizeParam(request.volumeSize))
        }
        defer { plan.zeroizeSecrets() }

        if request.volumeSize > 0 {
            return try Envelope.runPartsOutput(
                plan: plan,
                volumeSize: request.volumeSize,
                context: request.context,
                execution: execution,
            )
        }
        return try [Envelope.runOutput(plan: plan, context: request.context, execution: execution)]
    }

    private func zipParts(
        entries: [StdKitArchiveEntry],
        store: Bool = false,
        dataDescriptor: Bool = false,
        encryption: StdKitEncryptionOptions? = nil,
        comment: String = "",
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        volumeSize: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        guard Data(comment.utf8).count <= ArchiveWrite.maximumCommentBytes else {
            throw StdKitError.invalidCall("The ZIP comment exceeds 65 535 bytes.")
        }

        return try write(
            ArchiveWrite(
                profile: .zipProfile,
                entries: entries,
                method: store ? 0 : nil,
                dataDescriptor: dataDescriptor,
                encryption: encryption,
                comment: comment,
                planningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                context: "zip create",
            ),
            execution: execution,
        )
    }

    public func packZIP(
        entries: [StdKitArchiveEntry],
        store: Bool = false,
        dataDescriptor: Bool = false,
        encryption: StdKitEncryptionOptions? = nil,
        comment: String = "",
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try zipParts(
            entries: entries,
            store: store,
            dataDescriptor: dataDescriptor,
            encryption: encryption,
            comment: comment,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            execution: execution,
        )[0]
    }

    private func sevenZipParts(
        entries: [StdKitArchiveEntry],
        options: StdKitSevenZipCompressionOptions,
        encryption: StdKitEncryptionOptions? = nil,
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        volumeSize: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        if let method = options.method, !(0 ... 14).contains(method) {
            throw StdKitError.invalidCall("The 7z entry method must be from 0 through 14.")
        }
        let headerEncode = options.headerEncode ?? 0

        guard headerEncode <= 2 else {
            throw StdKitError.invalidCall("The 7z header encoding must be 0, 1, or 2.")
        }
        guard headerEncode != 2 || !(encryption?.password.isEmpty ?? true) else {
            throw StdKitError.invalidCall("7z header encryption needs a password.")
        }

        return try write(
            ArchiveWrite(
                profile: .sevenZipProfile,
                entries: entries,
                method: options.method.map(UInt64.init),
                encryption: encryption,
                header: headerEncode == 0 ? nil : StdKitParameterSpec.sevenZipHeaderParam(headerEncode),
                planningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                context: "7z create",
            ),
            execution: execution,
        )
    }

    public func packSevenZip(
        entries: [StdKitArchiveEntry],
        methodOverride: Int? = nil,
        headerEncode: UInt64 = 0,

        encryption: StdKitEncryptionOptions? = nil,
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try sevenZipParts(
            entries: entries,
            options: StdKitSevenZipCompressionOptions(method: methodOverride, headerEncode: headerEncode),
            encryption: encryption,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            execution: execution,
        )[0]
    }

    private static func rarPayload(
        _ entries: [StdKitArchiveEntry],
    ) throws -> [StdKitArchiveEntry] {
        try entries.compactMap { entry -> StdKitArchiveEntry? in
            switch entry.kind {
            case .file:
                entry

            case .directory:
                nil

            case .symlink:
                StdKitArchiveEntry(
                    path: entry.path,
                    kind: .file,
                    content: entry.content ?? Data((entry.linkName ?? "").utf8),
                    modificationTime: entry.modificationTime,
                    mode: entry.mode,
                )

            case .hardlink:
                throw StdKitError.unsupportedOperation(
                    "RAR5 creation cannot express the hard link at \(entry.path).",
                )
            }
        }
    }

    private func rarParts(
        entries: [StdKitArchiveEntry],
        options: StdKitRARCompressionOptions,
        encryption: StdKitEncryptionOptions? = nil,
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        volumeSize: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        guard options.method <= 5 else {
            throw StdKitError.invalidCall("The RAR method must be from 0 through 5.")
        }
        guard !options.encryptHeaders || !(encryption?.password.isEmpty ?? true) else {
            throw StdKitError.invalidCall("RAR header encryption needs a password.")
        }
        guard options.recoveryPercent <= StdKitRARCompressionOptions.maxRecoveryPercent else {
            throw StdKitError.invalidCall(
                "The RAR recovery record cannot exceed \(StdKitRARCompressionOptions.maxRecoveryPercent) percent.",
            )
        }
        guard options.recoveryPercent == 0 || (volumeSize == 0 && !options.encryptHeaders) else {
            throw StdKitError.invalidCall(
                "A RAR recovery record cannot ride a volume set or encrypted headers.",
            )
        }

        return try write(
            ArchiveWrite(
                profile: .rarProfile,
                entries: Self.rarPayload(entries),
                method: options.method,
                encryption: encryption,
                header: StdKitParameterSpec.rarHeaderParam(options),
                recoveryPercent: options.recoveryPercent,
                planningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                context: "rar create",
            ),
            execution: execution,
        )
    }

    public func packRAR(
        entries: [StdKitArchiveEntry],
        options: StdKitRARCompressionOptions = .init(),
        encryption: StdKitEncryptionOptions? = nil,
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try rarParts(
            entries: entries,
            options: options,
            encryption: encryption,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            execution: execution,
        )[0]
    }

    private func tarParts(
        entries: [StdKitArchiveEntry],
        usesPlanningBound: Bool,
        resourceLimit: UInt64,
        volumeSize: UInt64,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        try write(
            ArchiveWrite(
                profile: .tarProfile,
                entries: entries,
                planningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                context: "tar create",
            ),
            execution: execution,
        )
    }

    public func writeTAR(
        entries: [StdKitArchiveEntry],
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try tarParts(
            entries: entries,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            volumeSize: 0,
            execution: execution,
        )[0]
    }

    public func encodeFlate(
        payload: Data,
        container: StdKitFlateContainer,
        options: StdKitFlateCompressionOptions = .init(),
        gzipMetadata: StdKitGzipMetadataOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let profile: StdKitID
        var params: [StdKitParameterSpec] = []
        switch container {
        case .raw:
            profile = .deflateProfile
            params = StdKitParameterSpec.deflateParams(options)

        case .gzip:
            profile = .gzipProfile
            params = StdKitParameterSpec.deflateParams(options)
            params.append(contentsOf: StdKitParameterSpec.gzipMetadataParams(gzipMetadata))

        case .zlib:
            profile = .zlibProfile
        }
        return try Envelope.runOutput(
            plan: StdKitCallPlan.write(
                profile,
                payload: payload,
                params: params,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
            ),
            context: "\(container.rawValue) encode",
            execution: execution,
        )
    }

    public func createArchive(
        _ format: Format,
        sourceURLs: [URL],
        store: Bool,
        flate: StdKitFlateCompressionOptions,
        encryption: StdKitEncryptionOptions? = nil,
        exclusions: [Exclusions.Rule] = [],
        sevenZip: StdKitSevenZipCompressionOptions = .init(),
        zipComment: String = "",
        zipDataDescriptor: Bool = false,
        gzipMetadata: StdKitGzipMetadataOptions = .init(),
        zstd: StdKitZstdCompressionOptions = .init(),
        lzma: StdKitLzmaCompressionOptions = .init(),
        xz: StdKitXZCompressionOptions = .init(),
        bzip2: StdKitBzip2CompressionOptions = .init(),
        brotli: StdKitBrotliCompressionOptions = .init(),
        rar: StdKitRARCompressionOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try createArchiveParts(
            format,
            sourceURLs: sourceURLs,
            store: store,
            flate: flate,
            encryption: encryption,
            exclusions: exclusions,
            sevenZip: sevenZip,
            zipComment: zipComment,
            zipDataDescriptor: zipDataDescriptor,
            gzipMetadata: gzipMetadata,
            zstd: zstd,
            lzma: lzma,
            xz: xz,
            bzip2: bzip2,
            brotli: brotli,
            rar: rar,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            execution: execution,
        )[0]
    }

    public func createArchiveParts(
        _ format: Format,
        sourceURLs: [URL],
        store: Bool,
        flate: StdKitFlateCompressionOptions,
        encryption: StdKitEncryptionOptions? = nil,
        exclusions: [Exclusions.Rule] = [],
        sevenZip: StdKitSevenZipCompressionOptions = .init(),
        zipComment: String = "",
        zipDataDescriptor: Bool = false,
        gzipMetadata: StdKitGzipMetadataOptions = .init(),
        zstd: StdKitZstdCompressionOptions = .init(),
        lzma: StdKitLzmaCompressionOptions = .init(),
        xz: StdKitXZCompressionOptions = .init(),
        bzip2: StdKitBzip2CompressionOptions = .init(),
        brotli: StdKitBrotliCompressionOptions = .init(),
        rar: StdKitRARCompressionOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        volumeSize: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        let entries = try StdKitIngestor.textEntries(
            from: sourceURLs,
            exclusions: exclusions,
            execution: execution,
        )
        return try writeContainer(
            format: format,
            entries: entries,
            store: store,
            flate: flate,
            encryption: encryption,
            sevenZip: sevenZip,
            zipComment: zipComment,
            zipDataDescriptor: zipDataDescriptor,
            gzipMetadata: gzipMetadata,
            zstd: zstd,
            lzma: lzma,
            xz: xz,
            bzip2: bzip2,
            brotli: brotli,
            rar: rar,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            volumeSize: volumeSize,
            execution: execution,
        )
    }

    private func writeContainer(
        format: Format,
        entries: [StdKitArchiveEntry],
        store: Bool = false,
        flate: StdKitFlateCompressionOptions = .init(),
        encryption: StdKitEncryptionOptions? = nil,
        sevenZip: StdKitSevenZipCompressionOptions = .init(),
        zipComment: String = "",
        zipDataDescriptor: Bool = false,
        gzipMetadata: StdKitGzipMetadataOptions = .init(),
        zstd: StdKitZstdCompressionOptions = .init(),
        lzma: StdKitLzmaCompressionOptions = .init(),
        xz: StdKitXZCompressionOptions = .init(),
        bzip2: StdKitBzip2CompressionOptions = .init(),
        brotli: StdKitBrotliCompressionOptions = .init(),
        rar: StdKitRARCompressionOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        volumeSize: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [Data] {
        let container = try format.container(for: .create)
        guard volumeSize == 0 || container.splitCreation else {
            throw StdKitError.unsupportedOperation(
                "Split creation is unsupported for \(format.rawValue) archives.",
            )
        }

        if container.isComposedTar, let wrapping = container.wrapping {
            let tar = try tarParts(
                entries: entries,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: 0,
                execution: execution,
            )[0]
            if let flateContainer = wrapping.flateContainer {
                return try [
                    encodeFlate(
                        payload: tar,
                        container: flateContainer,
                        options: flate,
                        gzipMetadata: gzipMetadata,
                        usesPlanningBound: usesPlanningBound,
                        resourceLimit: resourceLimit,
                        execution: execution,
                    ),
                ]
            }
            return try [
                encode(
                    payload: tar,
                    codec: wrapping.codec,
                    flate: flate,
                    zstd: zstd,
                    lzma: lzma,
                    xz: xz,
                    bzip2: bzip2,
                    brotli: brotli,
                    usesPlanningBound: usesPlanningBound,
                    resourceLimit: resourceLimit,
                    execution: execution,
                ),
            ]
        }

        return switch container.profile {
        case .zipProfile:
            try zipParts(
                entries: entries,
                store: store,
                dataDescriptor: zipDataDescriptor,
                encryption: encryption,
                comment: zipComment,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        case .tarProfile:
            try tarParts(
                entries: entries,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        case .sevenZipProfile:
            try sevenZipParts(
                entries: entries,
                options: sevenZip,
                encryption: encryption,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        case .rarProfile:
            try rarParts(
                entries: entries,
                options: rar,
                encryption: encryption,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        default:
            try write(
                ArchiveWrite(
                    profile: container.profile,
                    entries: entries,
                    planningBound: usesPlanningBound,
                    resourceLimit: resourceLimit,
                    volumeSize: volumeSize,
                    context: "\(container.profileName) create",
                ),
                execution: execution,
            )
        }
    }

    private static func archivePlan(
        profile: StdKitID,
        entries: [StdKitArchiveEntry],
        method: UInt64?,
        dataDescriptor: Bool,
        comment: String,
        planningBound: Bool,
        resourceLimit: UInt64,
    ) -> StdKitCallPlan {
        var params = entries.map {
            StdKitParameterSpec.entry(children: entryChildren(
                for: $0,
                profile: profile,
                methodOverride: method,
                dataDescriptor: dataDescriptor,
            ))
        }
        if !comment.isEmpty {
            params.append(.bytes(.init(
                family: StdKitParameterFamily.archive,
                ordinal: StdKitArchiveParameter.comment,
                data: Data(comment.utf8),
                commands: StdKitParameterSpec.queryWrite,
                direction: .in,
            )))
        }
        return StdKitCallPlan(
            operation: .write,
            profile: profile,
            targetCommand: nil,
            source: .empty,
            capabilities: StdKitResourceCapability.directBuffer,
            params: params,
            usesPlanningBound: planningBound,
            resourceLimit: resourceLimit,
        )
    }

    private static func entryChildren(
        for entry: StdKitArchiveEntry,
        profile: StdKitID,
        methodOverride: UInt64?,
        dataDescriptor: Bool,
    ) -> [StdKitParameterSpec.EntryChild] {
        let entryName = entry.kind == .directory && !entry.path.hasSuffix("/")
            ? entry.path + "/"
            : entry.path
        var children: [StdKitParameterSpec.EntryChild] = [
            .bytes(
                ordinal: StdKitArchiveParameter.entryName,
                data: Data(entryName.utf8),
                commands: StdKitCommandMask.all,
                direction: .inOut,
            ),
            .bytes(
                ordinal: StdKitArchiveParameter.entryData,
                data: entry.content ?? Data(),
                commands: StdKitCommandMask.all,
                direction: .in,
            ),
        ]
        if let methodOverride {
            children.append(.scalar(
                ordinal: StdKitArchiveParameter.entryMethod,
                value: methodOverride,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }
        if profile == .zipProfile, dataDescriptor {
            children.append(.scalar(
                ordinal: StdKitZipParameter.dataDescriptor,
                value: 1,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }

        if [.zipProfile, .tarProfile, .rarProfile, .xipProfile, .apfsProfile, .pkgProfile]
            .contains(profile) {
            children.append(.scalar(
                ordinal: StdKitArchiveParameter.entryMtime,
                value: entry.modificationTime ?? 0,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }

        if profile == .zipProfile, let mode = entry.mode {
            children.append(.scalar(
                ordinal: StdKitArchiveParameter.entryMode,
                value: mode,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }
        if profile == .tarProfile {
            children.append(contentsOf: tarChildren(for: entry))
        }
        return children
    }

    private static func tarChildren(for entry: StdKitArchiveEntry) -> [StdKitParameterSpec.EntryChild] {
        let typeflag: UInt64 =
            switch entry.kind {
            case .file:
                0x30

            case .directory:
                0x35

            case .symlink:
                0x32

            case .hardlink:
                0x31
            }
        var children: [StdKitParameterSpec.EntryChild] = [
            .scalar(
                ordinal: StdKitArchiveParameter.entryTypeflag,
                value: typeflag,
                commands: StdKitParameterSpec.queryWrite,
            ),
        ]
        if let link = entry.linkName {
            children.append(.bytes(
                ordinal: StdKitArchiveParameter.entryLinkName,
                data: Data(link.utf8),
                commands: StdKitParameterSpec.queryWrite,
                direction: .in,
            ))
        }
        children.append(.scalar(
            ordinal: StdKitArchiveParameter.entryUid,
            value: 0,
            commands: StdKitParameterSpec.queryWrite,
        ))
        if let mode = entry.mode {
            children.append(.scalar(
                ordinal: StdKitArchiveParameter.entryMode,
                value: mode,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }
        return children
    }
}

public enum ExtractionReveal {
    public static func topLevelURLs(for written: [URL], in destination: URL) -> [URL] {
        let root = destination.standardizedFileURL
        let base = root.pathComponents
        var seen: Set<String> = []
        var top: [URL] = []
        for url in written {
            let standardized = url.standardizedFileURL
            let parts = standardized.pathComponents
            let item: URL = if parts.starts(with: base), parts.count > base.count {
                if parts.count == base.count + 1 {
                    standardized
                } else {
                    root.appending(path: parts[base.count], directoryHint: .isDirectory)
                }
            } else {
                standardized
            }
            if seen.insert(item.path).inserted {
                top.append(item)
            }
        }
        return top
    }
}

@safe
public struct StdKitExtractor: Sendable {
    public init() {}

    public func extractTAR(
        archive: Data,
        to destination: URL,
        options: StdKitTARExtractionOptions = .init(),
        shouldContinue: @escaping @Sendable () -> Bool = { true },
        progress: TaskProgressHandler? = nil,
        quarantine: Quarantine.Mark? = nil,
        exclusions: [Exclusions.Rule] = [],
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> [URL] {
        try extract(
            ExtractionRequest(
                container: .tar,
                archive: archive,
                destination: destination,
                tar: options,
                shouldContinue: shouldContinue,
                progress: progress,
                quarantine: quarantine,
                exclusions: exclusions,
                resourceLimit: resourceLimit,
                execution: execution,
            ),
        ).writtenURLs
    }

    private struct ExtractionRequest: Sendable {
        var container: ArchiveContainer
        var archive: Data

        var volumes: [Data] = []
        var destination: URL
        var zip: StdKitZIPExtractionOptions = .init()
        var tar: StdKitTARExtractionOptions = .init()
        var password: String?
        var skipsUnreadable: Bool = false
        var shouldContinue: @Sendable () -> Bool
        var progress: TaskProgressHandler?
        var quarantine: Quarantine.Mark?
        var exclusions: [Exclusions.Rule] = []
        var resourceLimit: UInt64 = 0
        var execution: StdKitExecutionPreferences
    }

    private struct NameConflictPlan: Sendable {
        let renames: [Int: [String]]
        let conflicts: [NameConflict]
    }

    private struct ExtractionResult: Sendable {
        let writtenURLs: [URL]
        let nameConflicts: [NameConflict]

        let skippedUnreadablePaths: [String]
        let skippedUnreadableCount: Int
    }

    private func extract(_ request: ExtractionRequest) throws -> ExtractionResult {
        let entries: [StdKitInspectedEntry] = if request.volumes.isEmpty {
            try ArchiveListing.inspect(
                request.container,
                source: .data(request.archive, decompression: .init()),
                password: request.password,
                execution: request.execution,
            )
        } else {
            try KernelClient.list(
                volumeParts: [request.archive] + request.volumes,
            ).entries
        }
        return try run(entries: entries, request: request)
    }

    public func extract(
        archiveURL: URL,
        format: Format,
        to destination: URL,
        stripComponents: UInt64 = 0,
        zip: StdKitZIPExtractionOptions = .init(),
        tar: StdKitTARExtractionOptions = .init(),
        decompression: StdKitDecompressionOptions = .init(),
        password: String? = nil,

        skipsUnreadable: Bool = false,
        shouldContinue: @escaping @Sendable () -> Bool = { !Task.isCancelled },
        progress: TaskProgressHandler? = nil,
        inheritsQuarantine: Bool = false,
        exclusions: [Exclusions.Rule] = [],
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> StdKitExtractionOutcome {
        let quarantine = inheritsQuarantine
            ? Quarantine.mark(at: archiveURL)
            : nil

        var zipOptions = zip
        var tarOptions = tar
        if stripComponents > 0 {
            zipOptions.stripComponents = stripComponents
            tarOptions.stripComponents = stripComponents
        }

        let container = try format.container(for: .extract)
        let (archive, volumes) = try Self.sourceData(
            archiveURL: archiveURL,
            container: container,
            decompression: decompression,
            execution: execution,
        )
        let result = try extract(
            ExtractionRequest(
                container: container.isComposedTar ? .tar : container,
                archive: archive,
                volumes: volumes,
                destination: destination,
                zip: zipOptions,
                tar: tarOptions,
                password: password,
                skipsUnreadable: skipsUnreadable,
                shouldContinue: shouldContinue,
                progress: progress,
                quarantine: quarantine,
                exclusions: exclusions,
                resourceLimit: resourceLimit,
                execution: execution,
            ),
        )
        return StdKitExtractionOutcome(
            destination: destination,
            writtenURLs: result.writtenURLs,
            nameConflicts: result.nameConflicts,
            skippedUnreadablePaths: result.skippedUnreadablePaths,
            skippedUnreadableCount: result.skippedUnreadableCount,
        )
    }

    private static func sourceData(
        archiveURL: URL,
        container: ArchiveContainer,
        decompression: StdKitDecompressionOptions,
        execution: StdKitExecutionPreferences,
    ) throws -> (archive: Data, volumes: [Data]) {
        let parts = try VolumeSet.volumeParts(at: archiveURL, execution: execution)
        if !parts.isEmpty {
            return (parts[0], Array(parts.dropFirst()))
        }
        if container.isComposedTar {
            return try (container.tarSource(from: archiveURL, decompression: decompression, execution: execution), [])
        }
        return try (archiveURL.archiveInputData(execution: execution), [])
    }

    private struct ExtractionContext: Sendable {
        var destination: URL
        var profile: StdKitID
        var archive: Data

        var volumes: [Data]
        var encryption: StdKitEncryptionOptions?
        var resourceLimit: UInt64
        var execution: StdKitExecutionPreferences
        var quarantine: Quarantine.Mark?
        var ignoreModes: Bool
        var excludeEmptyDirectories: Bool
        var populatedDirectories: Set<String>
        var totalBytes: UInt64?
        var progress: TaskProgressHandler?
        var stripComponents: Int
        var allowBackslashes: Bool
        var readsThroughKernel: Bool

        var shouldContinue: @Sendable () -> Bool

        var kindCounters: [StdKitArchiveEntryKind: Meters.Counter]
        var bytesCounter: Meters.Counter
    }

    private struct ExtractionState {
        var bytesProcessed: UInt64 = 0
        var written: [URL] = []

        var verifiedDirectories: Set<String> = []

        var declaredDirectories: [DeclaredDirectory] = []

        var skippedUnreadablePaths: [String] = []
        var skippedUnreadableCount = 0
    }

    private struct DeclaredDirectory {
        let url: URL
        let mode: UInt32?
        let mtime: UInt64?
    }

    private static func kindCounters() -> [StdKitArchiveEntryKind: Meters.Counter] {
        let meters = Log.shared.meters
        var counters: [StdKitArchiveEntryKind: Meters.Counter] = [:]
        counters.reserveCapacity(4)
        for kind in [StdKitArchiveEntryKind.file, .directory, .symlink, .hardlink] {
            counters[kind] = meters.counter("engine.extract.kind.\(kind.rawValue)")
        }
        return counters
    }

    private static let readAheadWindowFloor = 8

    private static func entryReadConcurrency(_ execution: StdKitExecutionPreferences) -> Int {
        let requested = execution.entryReadConcurrency
        return requested > 0 ? requested : max(1, ProcessInfo.processInfo.processorCount / 2)
    }

    private func run(
        entries: [StdKitInspectedEntry],
        request: ExtractionRequest,
    ) throws -> ExtractionResult {
        let container = request.container
        let destination = request.destination
        let archive = request.archive
        let volumes = request.volumes
        let profile = container.profile
        let stripComponents = container == .zip
            ? Int(clamping: request.zip.stripComponents)
            : Int(clamping: request.tar.stripComponents)
        let excludeEmptyDirectories = request.tar.excludeEmptyDirectories
        let ignoreModes = request.tar.ignoreModes
        let allowBackslashes = container == .zip ? request.zip.allowBackslashes : false
        let readsThroughKernel = container.readsThroughKernel
        let encryption = request.password.map { StdKitEncryptionOptions(password: $0) }
        let skipsUnreadable = request.skipsUnreadable
        let shouldContinue = request.shouldContinue
        let progress = request.progress
        let quarantine = request.quarantine
        let exclusions = request.exclusions
        let resourceLimit = request.resourceLimit
        let execution = request.execution
        let evaluator = Exclusions.evaluator(for: exclusions)
        let hasCredential = !(encryption?.password.isEmpty ?? true)

        let accountedTotal = try Self.requireWritableTarget(
            entries: entries,
            stripComponents: stripComponents,
            allowBackslashes: allowBackslashes,
            evaluator: evaluator,
            hasCredential: hasCredential,
            skipsUnreadable: skipsUnreadable,
        )
        let createdDestination = try Self.prepareDestination(destination, quarantine: quarantine)

        var finished = false
        defer {
            if !finished, createdDestination {
                Self.discardEmptyDestination(destination)
            }
        }

        let context = ExtractionContext(
            destination: destination,
            profile: profile,
            archive: archive,
            volumes: volumes,
            encryption: encryption,
            resourceLimit: resourceLimit,
            execution: execution,
            quarantine: quarantine,
            ignoreModes: ignoreModes,
            excludeEmptyDirectories: excludeEmptyDirectories,
            populatedDirectories: Self.populatedDirectories(entries: entries, evaluator: evaluator),

            totalBytes: accountedTotal,
            progress: progress,
            stripComponents: stripComponents,
            allowBackslashes: allowBackslashes,
            readsThroughKernel: readsThroughKernel,
            shouldContinue: shouldContinue,
            kindCounters: Self.kindCounters(),
            bytesCounter: Log.shared.meters.counter("engine.extract.bytes"),
        )

        let kernelSession: KernelClient.Session? = if volumes.isEmpty {
            try? unsafe KernelClient.Session.open(
                .image(archive),
                password: nil,
                hint: KERNEL_FORMAT_UNKNOWN,
            )
        } else {
            nil
        }
        var state = ExtractionState()

        var stripped = 0

        let conflictPlan = Self.conflictRenames(
            entries: entries,
            stripComponents: stripComponents,
            allowBackslashes: allowBackslashes,
            caseSensitive: Self.caseSensitiveNames(at: context.destination),
        )
        let eligibility = unsafe Self.parallelReadEligibility(
            entries: entries,
            evaluator: evaluator,
            hasCredential: hasCredential,
            kernelSession: kernelSession,
            context: context,
        )

        var chunkResults: [Int: Result<Data, any Error>] = [:]
        var chunkCursor = 0

        func takePrefetched(_ ordinal: Int) throws -> Data? {
            guard eligibility.eligibleSet.contains(ordinal) else { return nil }

            if chunkResults[ordinal] == nil {
                try refillChunks(through: ordinal)
            }
            guard let outcome = chunkResults.removeValue(forKey: ordinal) else {
                throw StdKitError.internalFailure("The read group lost ordinal \(ordinal).")
            }

            return try outcome.get()
        }

        func refillChunks(through ordinal: Int) throws {
            let window = eligibility.window
            var chunk: [Int] = []
            while chunkCursor < eligibility.eligible.count,
                  eligibility.eligible[chunkCursor] <= ordinal + window {
                chunk.append(eligibility.eligible[chunkCursor])
                chunkCursor += 1
            }
            guard !chunk.isEmpty else { return }

            let targets = chunk.map { ordinal in
                Envelope.EntryReadTarget(
                    profile: context.profile,
                    source: context.archive,
                    ordinal: UInt64(ordinal),
                    expectedSize: entries[ordinal].size,
                    volumes: context.volumes,
                )
            }
            let results = try unsafe Envelope.readEntriesGroup(
                targets,
                concurrency: eligibility.concurrency,
                context: "extract \(entries[chunk[0]].path) batch",
                encryption: context.encryption,
                resourceLimit: context.resourceLimit,
                execution: context.execution,
                shouldContinue: shouldContinue,
            )
            chunkResults = Dictionary(uniqueKeysWithValues: zip(chunk, results))
        }

        for (ordinal, entry) in entries.enumerated() {
            guard shouldContinue() else { throw CancellationError() }

            if evaluator.isExcluded(path: entry.path) {
                continue
            }

            if Self.needsCredential(entry, hasCredential: hasCredential) {
                state.skippedUnreadableCount += 1
                if state.skippedUnreadablePaths.count < Self.maximumReportedSkips {
                    state.skippedUnreadablePaths.append(entry.path)
                }
                continue
            }

            let components = try conflictPlan.renames[ordinal] ?? Self.targetComponents(
                rawPath: entry.path,
                stripComponents: stripComponents,
                allowBackslashes: allowBackslashes,
            )
            guard !components.isEmpty else {
                if stripComponents > 0 {
                    stripped += 1
                }
                continue
            }

            context.kindCounters[entry.kind]?.increment()
            switch entry.kind {
            case .directory:
                try Self.writeDirectory(context: context, state: &state, entry: entry, components: components)

            case .symlink:
                try Self.writeSymlink(context: context, state: &state, entry: entry, ordinal: ordinal, components: components)

            case .hardlink:
                try Self.writeHardlink(context: context, state: &state, entry: entry, components: components)

            case .file:
                let prefetched = try takePrefetched(ordinal)
                try unsafe Self.writeFile(
                    context: context,
                    state: &state,
                    entry: entry,
                    ordinal: ordinal,
                    components: components,
                    kernelSession: kernelSession,
                    prefetched: prefetched,
                )
            }
        }
        try Self.applyDeclaredDirectoryMetadata(context: context, state: state)
        if stripped > 0 {
            Log.shared.meters.counter("engine.extract.stripped").increment(by: Int64(stripped))
        }
        Logs.emit(
            "engine.extract.summary",
            category: .engine,
            level: .debug,
            fields: [
                "entries": .integer(Int64(entries.count)),
                "written": .integer(Int64(state.written.count)),
                "stripped": .integer(Int64(stripped)),
                "bytes": .integer(Int64(clamping: state.bytesProcessed)),
                "parallelReads": .integer(Int64(eligibility.eligible.count)),
                "skipped": .integer(Int64(state.skippedUnreadableCount)),
            ],
        )

        finished = true
        return ExtractionResult(
            writtenURLs: state.written,
            nameConflicts: conflictPlan.conflicts,
            skippedUnreadablePaths: state.skippedUnreadablePaths,
            skippedUnreadableCount: state.skippedUnreadableCount,
        )
    }

    private static let maximumReportedSkips = 8

    private static func needsCredential(_ entry: StdKitInspectedEntry, hasCredential: Bool) -> Bool {
        !hasCredential && entry.isEncrypted && entry.kind != .directory
    }

    private static func requireWritableTarget(
        entries: [StdKitInspectedEntry],
        stripComponents: Int,
        allowBackslashes: Bool,
        evaluator: Exclusions.Evaluator,
        hasCredential: Bool,
        skipsUnreadable: Bool,
    ) throws -> UInt64? {
        var considered = 0
        var writable = 0
        var unreadable = 0
        var accounted: UInt64? = 0
        for entry in entries where !evaluator.isExcluded(path: entry.path) {
            considered += 1

            if Self.needsCredential(entry, hasCredential: hasCredential) {
                guard skipsUnreadable else { throw StdKitError.passwordRequired() }

                unreadable += 1

                continue
            }
            let components = try targetComponents(
                rawPath: entry.path,
                stripComponents: stripComponents,
                allowBackslashes: allowBackslashes,
            )
            if !components.isEmpty {
                writable += 1

                if entry.kind != .directory {
                    accounted = accounted.addingClamped(entry.size)
                }
            }
        }

        if considered > 0, writable == 0, unreadable > 0 {
            throw StdKitError.passwordRequired()
        }
        guard stripComponents > 0, considered > 0, writable == 0 else { return accounted }

        throw StdKitError.invalidOutput(
            "component stripping removed every entry, so nothing was written",
        )
    }

    private static func discardEmptyDestination(_ destination: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: destination.fileSystemPath),
              contents.isEmpty
        else { return }

        try? FileManager.default.removeItem(at: destination)
    }

    private static func caseSensitiveNames(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))
            .flatMap(\.volumeSupportsCaseSensitiveNames) ?? false
    }

    private static func conflictRenames(
        entries: [StdKitInspectedEntry],
        stripComponents: Int,
        allowBackslashes: Bool,
        caseSensitive: Bool,
    ) -> NameConflictPlan {
        let paths: [[String]] = entries.map { entry in
            (try? targetComponents(
                rawPath: entry.path,
                stripComponents: stripComponents,
                allowBackslashes: allowBackslashes,
            )) ?? []
        }
        func key(_ components: [String]) -> [String] {
            components.map {
                let composed = $0.precomposedStringWithCanonicalMapping
                return caseSensitive ? composed : composed.lowercased()
            }
        }

        var directories = Set<[String]>()
        for (entry, components) in zip(entries, paths) where !components.isEmpty {
            let parents = entry.kind == .directory ? components : Array(components.dropLast())
            guard !parents.isEmpty else { continue }

            for count in 1 ... parents.count {
                directories.insert(key(Array(parents.prefix(count))))
            }
        }

        let reserved = Set(paths.filter { !$0.isEmpty }.map(key))
        var claimed = Set<[String]>()
        var renames: [Int: [String]] = [:]
        var conflicts: [NameConflict] = []
        for (ordinal, entry) in entries.enumerated() where entry.kind != .directory {
            let components = paths[ordinal]
            guard !components.isEmpty else { continue }

            let normalized = key(components)
            guard directories.contains(normalized) || claimed.contains(normalized) else {
                claimed.insert(normalized)
                continue
            }

            let leaf = components[components.count - 1]
            let parent = Array(components.dropLast())
            var suffix = 1
            var candidate: [String]
            repeat {
                candidate = parent + ["\(leaf) (conflict \(suffix))"]
                suffix += 1
            } while reserved.contains(key(candidate))
                || directories.contains(key(candidate))
                || claimed.contains(key(candidate))

            let writtenAs = candidate.joined(separator: "/")
            claimed.insert(key(candidate))
            renames[ordinal] = candidate
            conflicts.append(NameConflict(entryPath: entry.path, writtenAsPath: writtenAs))
            Log.shared.meters.counter("engine.extract.nameConflict").increment()
            Logs.emit(
                "engine.extract.nameConflict",
                category: .engine,
                level: .notice,
                message: "\(entry.path) collides with another entry; writing its bytes as \(writtenAs).",
                fields: [
                    "entry": .text(entry.path),
                    "writtenAs": .text(writtenAs),
                ],
            )
        }
        return NameConflictPlan(renames: renames, conflicts: conflicts)
    }

    private struct ReadEligibility: Sendable {
        var eligible: [Int]
        var eligibleSet: Set<Int>
        var concurrency: Int
        var window: Int
    }

    private static func parallelReadEligibility(
        entries: [StdKitInspectedEntry],
        evaluator: Exclusions.Evaluator,
        hasCredential: Bool,
        kernelSession: KernelClient.Session?,
        context: ExtractionContext,
    ) -> ReadEligibility {
        let execution = context.execution
        let eligible: [Int] = if execution.parallelEntryReads {
            entries.enumerated().compactMap { ordinal, entry in
                guard entry.kind == .file, entry.size != 0,
                      entry.size.map({ $0 <= execution.effectiveMaxOutputAllocation }) ?? true,
                      !evaluator.isExcluded(path: entry.path),

                      !Self.needsCredential(entry, hasCredential: hasCredential),
                      let components = try? targetComponents(
                          rawPath: entry.path,
                          stripComponents: context.stripComponents,
                          allowBackslashes: context.allowBackslashes,
                      ), !components.isEmpty
                else { return nil }

                if unsafe kernelSession?.canServe(
                    ordinal: ordinal,
                    expectName: entry.path,
                    expectedSize: entry.size,
                ) != nil {
                    return nil
                }
                return ordinal
            }
        } else {
            []
        }
        let concurrency = entryReadConcurrency(execution)
        return ReadEligibility(
            eligible: eligible,
            eligibleSet: Set(eligible),
            concurrency: concurrency,
            window: max(2 * concurrency, readAheadWindowFloor),
        )
    }

    private static func writeDirectory(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        components: [String],
    ) throws {
        let populatedPath = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
        guard !context.excludeEmptyDirectories || context.populatedDirectories.contains(populatedPath) else {
            return
        }

        var resolved = Path(string: context.destination.path)
        for component in components {
            resolved = resolved.appending(component: component)
        }
        let preexisted = resolved.type() == .directory

        let directoryURL = try Self.createDirectoryURL(
            root: context.destination, components: components, quarantine: context.quarantine,
            verified: &state.verifiedDirectories,
        )
        if !context.ignoreModes, !preexisted {
            state.declaredDirectories.append(
                DeclaredDirectory(url: directoryURL, mode: entry.mode, mtime: entry.modificationTime),
            )
        }
        state.written.append(directoryURL)
        Self.report(context: context, state: state, entry: entry)
    }

    private static func applyDeclaredDirectoryMetadata(
        context: ExtractionContext,
        state: ExtractionState,
    ) throws {
        let ordered = state.declaredDirectories.enumerated().sorted { lhs, rhs in
            let lhsDepth = lhs.element.url.pathComponents.count
            let rhsDepth = rhs.element.url.pathComponents.count
            if lhsDepth != rhsDepth {
                return lhsDepth > rhsDepth
            }
            return lhs.offset < rhs.offset
        }
        for item in ordered {
            try applySanitizedMode(
                stored: item.element.mode,
                kind: .directory,
                execution: context.execution,
                targetPath: item.element.url.fileSystemPath,
                modificationTime: item.element.mtime,
            )
        }
    }

    private static func writeSymlink(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        ordinal: Int,
        components: [String],
    ) throws {
        try emit(context: context, state: &state, entry: entry, components: components) { staging, parent in
            let linkName = try Self.symlinkTarget(
                for: entry,
                ordinal: ordinal,
                source: SymlinkReadSource(
                    archive: context.archive,
                    profile: context.profile,
                    volumes: context.volumes,
                ),
                encryption: context.encryption,
                resourceLimit: context.resourceLimit,
                execution: context.execution,
            )
            try Self.validateSymlinkTarget(
                linkName,
                entryPath: entry.path,
                linkParent: parent,
                destination: context.destination,
            )
            try FileManager.default.createSymbolicLink(
                atPath: staging.fileSystemPath,
                withDestinationPath: linkName,
            )
            if let quarantine = context.quarantine {
                Quarantine.applyToLink(quarantine, at: staging)
            }
            return 0
        }
    }

    private static func writeHardlink(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        components: [String],
    ) throws {
        let content = try Self.hardlinkContent(
            for: entry,
            destination: context.destination,
            stripComponents: context.stripComponents,
            allowBackslashes: context.allowBackslashes,
            execution: context.execution,
        )
        try Self.emit(context: context, state: &state, entry: entry, components: components) { staging, _ in
            try Self.writeRegularFile(content, context: context, entry: entry, at: staging, progressBase: nil)
            return UInt64(content.count)
        }
    }

    private static func writeFile(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        ordinal: Int,
        components: [String],
        kernelSession: KernelClient.Session?,
        prefetched: Data?,
    ) throws {
        try requireSizeWithinCeiling(entry.size, path: entry.path, execution: context.execution)
        let progressBase = state.bytesProcessed
        try Self.emit(context: context, state: &state, entry: entry, components: components) { staging, _ in
            if let prefetched {
                try Self.writeRegularFile(
                    prefetched,
                    context: context,
                    entry: entry,
                    at: staging,
                    progressBase: progressBase,
                )
                return UInt64(prefetched.count)
            }
            if let size = entry.size, size == 0 {
                try Self.writeRegularFile(
                    Data(),
                    context: context,
                    entry: entry,
                    at: staging,
                    progressBase: progressBase,
                )
                return 0
            }
            if unsafe kernelSession?.canServe(
                ordinal: ordinal,
                expectName: entry.path,
                expectedSize: entry.size,
            ) != nil {
                let served = try unsafe kernelSession?.withStoredPayload(
                    ordinal: ordinal,
                    expectName: entry.path,
                    expectedSize: entry.size,
                ) { content in
                    try Self.writeRegularFile(
                        content,
                        context: context,
                        entry: entry,
                        at: staging,
                        progressBase: progressBase,
                    )
                }
                guard served == true else {
                    throw StdKitError.invalidData("extract \(entry.path): the stored payload left the batch.")
                }

                return entry.size ?? 0
            }
            if context.readsThroughKernel {
                throw StdKitError.resourceLimit(
                    "extract \(entry.path): the entry exceeds the kernel batch bound for this container.",
                )
            }
            let content = try Envelope.readEntry(
                Envelope.EntryReadTarget(
                    profile: context.profile,
                    source: context.archive,
                    ordinal: UInt64(ordinal),
                    expectedSize: entry.size,
                    volumes: context.volumes,
                ),
                context: "extract \(entry.path)",
                encryption: context.encryption,
                resourceLimit: context.resourceLimit,
                execution: context.execution,
            )
            try Self.writeRegularFile(
                content,
                context: context,
                entry: entry,
                at: staging,
                progressBase: progressBase,
            )
            return UInt64(content.count)
        }
    }

    private static func emit(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        components: [String],
        body: (_ staging: URL, _ parent: URL) throws -> UInt64,
    ) throws {
        guard let (parent, target) = try leafTarget(
            context: context,
            components: components,
            verified: &state.verifiedDirectories,
        ) else { return }

        try Self.rejectDirectoryTarget(at: target, entryPath: entry.path)
        let written = try Self.publish(at: target) { staging in
            try body(staging, parent)
        }
        Self.finishFile(
            context: context,
            state: &state,
            entry: entry,
            target: target,
            bytes: entry.size ?? written,
        )
    }

    private static func leafTarget(
        context: ExtractionContext,
        components: [String],
        verified: inout Set<String>,
    ) throws -> (parent: URL, target: URL)? {
        let parent = try Self.createDirectoryURL(
            root: context.destination, components: Array(components.dropLast()), quarantine: context.quarantine,
            verified: &verified,
        )
        guard let leaf = components.last else { return nil }

        return (parent, parent.appending(path: leaf, directoryHint: .notDirectory))
    }

    private static func publish<T>(
        at target: URL,
        prepare: (URL) throws -> T,
    ) throws -> T {
        let staging = Emission.stagingURL(near: target)
        do {
            let value = try prepare(staging)

            try Bookmarks.shared.coordinatedReplace(at: target) { _ in
                try Emission.publish(staging, over: target)
            }
            return value
        } catch {
            try? Emission.discard(staging)
            throw error
        }
    }

    private static let progressChunkSize = 1 << 20

    private static func writeRegularFile(
        _ content: Data,
        context: ExtractionContext,
        entry: StdKitInspectedEntry,
        at staging: URL,
        progressBase: UInt64?,
    ) throws {
        let file = try File(path: Path(string: staging.fileSystemPath), volume: FoundationVolume())
        if let progressBase, content.count > Self.progressChunkSize {
            let sink = try FileSink(file: file)
            var offset = 0
            while offset < content.count {
                try Self.requireContinue(context)
                let end = min(offset + Self.progressChunkSize, content.count)
                try sink.write(content.subdata(in: offset ..< end))
                offset = end

                guard end < content.count else { break }

                context.progress?(
                    TaskProgressReport(
                        bytesProcessed: progressBase.addingClamped(UInt64(offset)),
                        totalBytes: context.totalBytes,
                        entryName: entry.path,
                    ),
                )
            }
            try sink.close()
        } else {
            try Self.requireContinue(context)
            try file.write(content)
        }
        if !context.ignoreModes {
            try applySanitizedMode(
                stored: entry.mode,
                kind: entry.kind,
                execution: context.execution,
                targetPath: staging.fileSystemPath,
                modificationTime: entry.modificationTime,
            )
        }
        if let quarantine = context.quarantine {
            Quarantine.apply(quarantine, at: staging)
        }
    }

    private static func requireContinue(_ context: ExtractionContext) throws {
        guard context.shouldContinue() else { throw CancellationError() }
    }

    private static func finishFile(
        context: ExtractionContext,
        state: inout ExtractionState,
        entry: StdKitInspectedEntry,
        target: URL,
        bytes: UInt64,
    ) {
        state.bytesProcessed = state.bytesProcessed.addingClamped(bytes)
        context.bytesCounter.increment(by: Int64(clamping: bytes))
        state.written.append(target)
        report(context: context, state: state, entry: entry)
    }

    private static func report(context: ExtractionContext, state: ExtractionState, entry: StdKitInspectedEntry) {
        context.progress?(
            TaskProgressReport(
                bytesProcessed: state.bytesProcessed,
                totalBytes: context.totalBytes,
                entryName: entry.path,
            ),
        )
    }

    private static func requireSizeWithinCeiling(
        _ size: UInt64?,
        path: String,
        execution: StdKitExecutionPreferences,
        subject: String = "Entry",
    ) throws {
        guard let size, size > execution.effectiveMaxOutputAllocation else { return }

        throw StdKitError.resourceLimit(
            "\(subject) \(path) declares \(size) bytes, which exceeds the allocation ceiling.",
        )
    }

    static func sanitizedExtractionMode(
        stored: UInt32?,
        kind: StdKitArchiveEntryKind,
        execution: StdKitExecutionPreferences,
    ) -> UInt32 {
        guard let stored, stored != 0 else {
            let fallback = kind == .directory
                ? execution.extractDirectoryMode
                : execution.extractFileMode
            return fallback & 0o777
        }

        return stored & 0o777
    }

    static func applySanitizedMode(
        stored: UInt32?,
        kind: StdKitArchiveEntryKind,
        execution: StdKitExecutionPreferences,
        targetPath: String,
        modificationTime: UInt64?,
    ) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        attributes[.posixPermissions] = Int(sanitizedExtractionMode(
            stored: stored,
            kind: kind,
            execution: execution,
        ))
        if let mtime = modificationTime, mtime > 0 {
            attributes[.modificationDate] = Date(timeIntervalSince1970: TimeInterval(mtime))
        }
        try FileManager.default.setAttributes(attributes, ofItemAtPath: targetPath)
    }

    private static func symlinkTarget(
        for entry: StdKitInspectedEntry,
        ordinal: Int,
        source: SymlinkReadSource,
        encryption: StdKitEncryptionOptions? = nil,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> String {
        let archive = source.archive
        let profile = source.profile
        if let linkName = entry.linkName, !linkName.isEmpty {
            return linkName
        }
        guard let size = entry.size, size > 0 else {
            throw StdKitError.invalidOutput(
                "Symlink entry \(entry.path) declares no target data.",
            )
        }

        try Self.requireSizeWithinCeiling(size, path: entry.path, execution: execution, subject: "Symlink entry")

        let data = try Envelope.readEntry(
            Envelope.EntryReadTarget(
                profile: profile,
                source: archive,
                ordinal: UInt64(ordinal),
                expectedSize: entry.size,
                volumes: source.volumes,
            ),
            context: "read symlink target \(entry.path)",
            encryption: encryption,
            resourceLimit: resourceLimit,
            execution: execution,
        )
        guard let target = String(data: data, encoding: .utf8) else {
            throw StdKitError.invalidOutput(
                "Symlink entry \(entry.path) target is not valid UTF-8.",
            )
        }

        return target
    }

    static func hardlinkContent(
        for entry: StdKitInspectedEntry,
        destination: URL,
        stripComponents: Int,
        allowBackslashes: Bool,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        guard let linkName = entry.linkName, !linkName.isEmpty else {
            Logs.emit(
                "engine.extract.hardlinkMissingTarget",
                category: .engine,
                level: .notice,
                message: "Hardlink \(entry.path) declares no target; writing an empty file.",
                fields: ["entry": .text(entry.path)],
            )
            return Data()
        }
        guard let components = try? Self.targetComponents(
            rawPath: linkName,
            stripComponents: stripComponents,
            allowBackslashes: allowBackslashes,
        ), !components.isEmpty else {
            Logs.emit(
                "engine.extract.hardlinkOutsideDestination",
                category: .engine,
                level: .notice,
                message: "Hardlink \(entry.path) target lies outside the destination; writing an empty file.",
                fields: ["entry": .text(entry.path)],
            )
            return Data()
        }

        let source = destination.appending(
            path: components.joined(separator: "/"),
            directoryHint: .notDirectory,
        )
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            Logs.emit(
                "engine.extract.hardlinkSourceMissing",
                category: .engine,
                level: .notice,
                message: "Hardlink \(entry.path) target is not extracted yet; writing an empty file.",
                fields: ["entry": .text(entry.path)],
            )
            return Data()
        }

        do {
            return try source.fileContents(limitedTo: execution.effectiveMaxOutputAllocation)
        } catch let error as StdKitError {
            throw error
        } catch {
            Logs.emit(
                "engine.extract.hardlinkUnreadable",
                category: .engine,
                level: .notice,
                message: "Hardlink \(entry.path) target is unreadable; writing an empty file.",
                fields: ["entry": .text(entry.path)],
            )
            return Data()
        }
    }
}

private func kernelPathExists(_ path: UnsafePointer<CChar>?, _: UnsafeMutableRawPointer?) -> Bool {
    guard let path = unsafe path else { return false }

    return unsafe FileManager.default.fileExists(atPath: String(cString: path))
}

private func kernelReadLink(
    _ path: UnsafePointer<CChar>?,
    _ buffer: UnsafeMutablePointer<CChar>?,
    _ capacity: Int,
    _: UnsafeMutableRawPointer?,
) -> Bool {
    guard let path = unsafe path else { return false }

    let link = unsafe String(cString: path)
    guard let buffer = unsafe buffer, capacity > 0,
          let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link)
    else { return false }

    return unsafe copyCString(target, buffer, capacity)
}

private func kernelRealPath(
    _ path: UnsafePointer<CChar>?,
    _ buffer: UnsafeMutablePointer<CChar>?,
    _ capacity: Int,
    _: UnsafeMutableRawPointer?,
) -> Bool {
    guard let path = unsafe path else { return false }

    let input = unsafe String(cString: path)
    guard let buffer = unsafe buffer, capacity > 0 else { return false }

    let resolved = URL(filePath: input, directoryHint: .isDirectory)
        .resolvingSymlinksInPath().path
    return unsafe copyCString(resolved, buffer, capacity)
}

private let kernelPathOps: kernel_path_ops = {
    var ops = kernel_path_ops()
    unsafe ops.exists = kernelPathExists
    unsafe ops.read_link = kernelReadLink
    unsafe ops.real_path = kernelRealPath
    return ops
}()

private func copyCString(_ text: String, _ buffer: UnsafeMutablePointer<CChar>, _ capacity: Int) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count + 1 <= capacity else { return false }

    for (index, byte) in bytes.enumerated() {
        unsafe buffer[index] = CChar(bitPattern: byte)
    }
    unsafe buffer[bytes.count] = 0
    return true
}

extension StdKitExtractor {
    static func validateSymlinkTarget(
        _ linkName: String,
        entryPath: String,
        linkParent: URL,
        destination: URL,
    ) throws {
        var allowed = false
        let status = withUnsafePointer(to: kernelPathOps) { ops in
            linkName.withCString { target in
                linkParent.path.withCString { parent in
                    destination.fileSystemPath.withCString { root in
                        unsafe kernel_path_validate_symlink(
                            kernelSlice(target),
                            kernelSlice(parent),
                            kernelSlice(root),
                            ops, nil, &allowed,
                        )
                    }
                }
            }
        }
        try kernelCheck(status, context: "Symlink validation for \(entryPath)")
        guard allowed else {
            let reason = symlinkRejectionReason(linkName)
            Self.noteSymlinkRejection(entryPath: entryPath, message: "Symlink entry \(entryPath) \(reason)")
            throw StdKitError.invalidOutput("Symlink entry \(entryPath) \(reason)")
        }
    }

    private static func symlinkRejectionReason(_ linkName: String) -> String {
        if linkName.isEmpty { return "has no link target." }
        if linkName.utf8.count > Int(KERNEL_PATH_LIMIT) { return "target exceeds the length limit." }
        if linkName.hasPrefix("/") { return "target is absolute." }
        if linkName.hasPrefix("~") { return "target points to a home directory." }
        if linkName.contains("\0") { return "target contains a null byte." }
        return "target escapes the destination."
    }

    private static func noteSymlinkRejection(entryPath: String, message: String) {
        Log.shared.meters.counter("engine.extract.symlinkRejected").increment()
        Logs.emit(
            "engine.extract.symlinkRejected",
            category: .engine,
            level: .notice,
            message: message,
            fields: ["entry": .text(entryPath)],
        )
    }

    private static func lexicallyNormalize(_ components: [String]) -> [String] {
        components.reduce(into: [String]()) { output, segment in
            switch segment {
            case "", ".":
                break

            case "..":
                _ = output.popLast()

            default:
                output.append(segment)
            }
        }
    }

    static func canonicalizedPath(_ path: String) -> String {
        let lexical = lexicallyNormalize(path.split(separator: "/").map(String.init))
        var existing: [String] = []
        for component in lexical {
            let candidate = "/" + (existing + [component]).joined(separator: "/")
            guard FileManager.default.fileExists(atPath: candidate) else { break }

            existing.append(component)
        }
        let tail = lexical.suffix(lexical.count - existing.count)
        let head = URL(filePath: "/" + existing.joined(separator: "/"), directoryHint: .isDirectory)
            .resolvingSymlinksInPath().path
        return tail.isEmpty ? head : head + "/" + tail.joined(separator: "/")
    }

    static func isDirectory(atPath path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory
    }

    static func isContained(_ path: String, in root: String) -> Bool {
        root == "/" || path == root || path.hasPrefix(root + "/")
    }

    static func rejectDirectoryTarget(at target: URL, entryPath: String) throws {
        guard isDirectory(atPath: target.fileSystemPath) else { return }

        throw StdKitError.invalidOutput(
            "Entry \(entryPath) would replace a directory.",
        )
    }

    static func populatedDirectories(
        entries: [StdKitInspectedEntry],
        evaluator: Exclusions.Evaluator,
    ) -> Set<String> {
        var populated = Set<String>()
        for entry in entries
            where entry.kind != .directory && !evaluator.isExcluded(path: entry.path) {
            var components = entry.path.split(separator: "/").map(String.init)

            _ = components.popLast()
            var partial = ""
            for component in components {
                partial += component + "/"
                populated.insert(String(partial.dropLast()))
            }
        }
        return populated
    }

    public static func targetComponents(
        rawPath: String,
        stripComponents: Int,
        allowBackslashes: Bool,
    ) throws -> [String] {
        var path = rawPath
        if path.contains("\\") {
            guard allowBackslashes else {
                throw StdKitError.invalidOutput(
                    "Entry path contains a backslash: \(rawPath). Enable allowBackslashes to accept it.",
                )
            }

            path = path.replacing("\\", with: "/")
        }
        guard !path.hasPrefix("/") else {
            throw StdKitError.invalidOutput("Entry path is absolute: \(rawPath).")
        }

        var components = path.split(separator: "/").map(String.init)
        if stripComponents > 0 {
            guard components.count > stripComponents else { return [] }

            components.removeFirst(stripComponents)
        }
        components = components.filter { !$0.isEmpty && $0 != "." }
        guard !components.isEmpty else { return [] }
        guard !components.contains("..") else {
            throw StdKitError.invalidOutput("Entry path escapes the destination: \(rawPath).")
        }

        return components
    }

    struct SymlinkReadSource: Sendable {
        var archive: Data
        var profile: StdKitID
        var volumes: [Data] = []
    }

    static func prepareDestination(_ destination: URL, quarantine: Quarantine.Mark?) throws -> Bool {
        _ = Emission.sweep(near: destination)
        let path = Path(string: destination.fileSystemPath)
        let existed = path.exists()
        _ = try path.makeDirectory(intermediate: true)

        if !existed, let quarantine {
            Quarantine.apply(quarantine, at: destination)
        }
        return !existed
    }

    @discardableResult
    static func createDirectoryURL(
        root: URL,
        components: [String],
        quarantine: Quarantine.Mark? = nil,
        verified: inout Set<String>,
    ) throws -> URL {
        var current = Path(string: root.path)
        for component in components {
            current = current.appending(component: component)

            guard !verified.contains(current.string) else { continue }

            if current.type() == .symlink {
                throw StdKitError.invalidOutput(
                    "Entry path would traverse the symlink at \(current.string).",
                )
            }
            let existed = current.exists()

            if existed, current.type() != .directory {
                throw StdKitError.invalidOutput(
                    "Entry path needs a directory at \(current.string), but a file already occupies it.",
                )
            }
            _ = try current.makeDirectory()

            if !existed, let quarantine {
                Quarantine.apply(quarantine, at: current.url)
            }
            verified.insert(current.string)
        }
        return current.url
    }
}
