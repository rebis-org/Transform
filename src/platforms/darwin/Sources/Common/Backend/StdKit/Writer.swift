public import Foundation
import StdK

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

        switch container.profile {
        case .zipProfile:
            return try zipParts(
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
            return try tarParts(
                entries: entries,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        case .sevenZipProfile:
            return try sevenZipParts(
                entries: entries,
                options: sevenZip,
                encryption: encryption,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        case .rarProfile:
            return try rarParts(
                entries: entries,
                options: rar,
                encryption: encryption,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

        default:
            return try write(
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
