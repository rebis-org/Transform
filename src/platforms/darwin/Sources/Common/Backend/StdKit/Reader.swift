public import Foundation
import Library
import Substrate

enum ArchiveListing {
    enum Source {
        case data(Data, decompression: StdKitDecompressionOptions)
        case file(URL)
    }

    static func inspect(
        _ container: ArchiveContainer,
        source: Source,
        password: String? = nil,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitInspectedEntry] {
        let inspected: [StdKitInspectedEntry]
        var stdkCount: UInt64?

        switch source {
        case let .data(data, decompression):
            let listing = try container.listingData(
                from: data,
                decompression: decompression,
                execution: execution,
            )
            if needsCount(container) {
                stdkCount = try queryCount(
                    container: container,
                    source: listing,
                    password: password,
                    execution: execution,
                )
            }
            inspected = try StdKitInspection.entries(of: container, in: listing, password: password)

        case let .file(url):
            if container.isComposedTar {
                return try inspect(
                    container,
                    source: .data(url.archiveInputData(execution: execution), decompression: .init()),
                    password: password,
                    execution: execution,
                )
            }
            if needsCount(container) {
                stdkCount = try queryCount(
                    container: container,
                    source: url.archiveInputData(execution: execution),
                    password: password,
                    execution: execution,
                )
            }
            inspected = try StdKitInspection.entries(
                of: container,
                openingFileAt: url,
                password: password,
                limit: execution.maxArchiveInputBytes,
            )
        }

        if let stdkCount {
            try confirm(stdkCount: stdkCount, parsedCount: inspected.count, container: container)
        }
        return inspected
    }

    private static func needsCount(_ container: ArchiveContainer) -> Bool {
        !container.readsThroughKernel && !container.forwardsListing
    }

    private static func queryCount(
        container: ArchiveContainer,
        source: Data,
        password: String?,
        execution: StdKitExecutionPreferences,
    ) throws -> UInt64 {
        var plan = StdKitCallPlan(
            operation: .query,
            profile: container.profile,
            targetCommand: .read,
            source: .bytes(source),
        )
        try plan.appendEncryption(password.map { StdKitEncryptionOptions(password: $0) })
        defer { plan.zeroizeSecrets() }
        let outcome = try unsafe Envelope.execute(
            plan: plan,
            sinkBuffer: UnsafeMutableBufferPointer(start: nil, count: 0),
            includeSink: false,
            execution: execution,
            context: "\(container.profileName) list",
        )
        _ = try Envelope.check(outcome, context: "\(container.profileName) list")
        return outcome.responseByteLength
    }

    private static func confirm(
        stdkCount: UInt64,
        parsedCount: Int,
        container: ArchiveContainer,
    ) throws {
        guard stdkCount == UInt64(parsedCount) else {
            throw StdKitError.invalidOutput(
                "\(container.profileName) list: StdK counted \(stdkCount) entries, but \(parsedCount) were parsed locally.",
            )
        }
    }
}

extension StdKitClient {
    public func listArchive(
        _ format: Format,
        sourceURL: URL,
        password: String? = nil,
        decompression: StdKitDecompressionOptions = .init(),
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitListedEntry] {
        let parts = try VolumeSet.volumeParts(at: sourceURL, execution: execution)
        if !parts.isEmpty {
            return try listVolumeArchive(parts: parts)
        }

        let container = try format.container(for: .browse)

        if execution.transport == .stream, !container.isComposedTar, VolumeSet.set(for: sourceURL) == nil {
            return try ArchiveListing.inspect(
                container,
                source: .file(sourceURL),
                password: password,
                execution: execution,
            )
            .map(\.listed)
        }
        return try listArchive(
            format,
            sourceData: sourceURL.archiveInputData(execution: execution),
            password: password,
            decompression: decompression,
            execution: execution,
        )
    }

    public func listArchive(
        _ format: Format,
        sourceData: Data,
        password: String? = nil,
        decompression: StdKitDecompressionOptions = .init(),
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitListedEntry] {
        try ArchiveListing.inspect(
            format.container(for: .browse),
            source: .data(sourceData, decompression: decompression),
            password: password,
            execution: execution,
        )
        .map(\.listed)
    }

    public func listVolumeArchive(parts: [Data]) throws -> [StdKitListedEntry] {
        try KernelClient.list(volumeParts: parts).entries.map(\.listed)
    }

    public func readEntry(
        _ format: Format,
        source: Data,
        ordinal: UInt64,
        expectedSize: UInt64?,
        context: String = "read entry",
        encryption: StdKitEncryptionOptions? = nil,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let container = try format.container(for: .readEntry)
        let containerData = try composedContainerData(for: container, source: source, execution: execution)
        if container.readsThroughKernel,
           let payload = try KernelClient.readEntry(
               containerData,
               ordinal: ordinal,
               ceiling: execution.effectiveMaxOutputAllocation,
               context: context,
           ) {
            return payload
        }
        return try Envelope.readEntry(
            Envelope.EntryReadTarget(
                profile: container.profile,
                source: containerData,
                ordinal: ordinal,
                expectedSize: expectedSize,
            ),
            context: context,
            encryption: encryption,
            resourceLimit: resourceLimit,
            execution: execution,
        )
    }

    private func composedContainerData(
        for container: ArchiveContainer,
        source: Data,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        guard container.isComposedTar, let codec = container.wrapping?.codec else { return source }

        if let cached = listingCache.value(for: source, codec: codec) { return cached }
        let decoded = try container.listingData(
            from: source,
            decompression: .init(),
            execution: execution,
        )
        listingCache.insert(decoded, for: source, codec: codec)
        return decoded
    }
}

enum StdKitInspection {
    static func entries(
        of container: ArchiveContainer,
        in data: Data,
        password: String? = nil,
    ) throws(StdKitError) -> [StdKitInspectedEntry] {
        let expected = container.kernelFormat
        let label = container.profileName
        guard let listing = try KernelClient.list(data, password: password, hint: expected),
              listing.format == expected
        else {
            throw StdKitError.invalidOutput("\(label): the kernel declined the container.")
        }

        return listing.entries
    }

    static func entries(
        of container: ArchiveContainer,
        openingFileAt url: URL,
        password: String? = nil,
        limit: UInt64,
    ) throws(StdKitError) -> [StdKitInspectedEntry] {
        let expected = container.kernelFormat
        let label = container.profileName
        guard let listing = try KernelClient.list(
                  openingFileAt: url,
                  password: password,
                  hint: expected,
                  limit: limit,
              ),
              listing.format == expected
        else {
            throw StdKitError.invalidOutput("\(label): the kernel declined the container.")
        }

        return listing.entries
    }
}

enum StdKitIngestor {
    private static let symlinkHopLimit = 40

    static func textEntries(
        from sourceURLs: [URL],
        exclusions: [Exclusions.Rule] = [],
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitArchiveEntry] {
        guard !sourceURLs.isEmpty else { return [] }

        let standardized = sourceURLs.map(\.standardizedFileURL)

        guard !standardized.contains(where: { $0.path == "/" }) else {
            throw StdKitError.unsupportedOperation(
                "Creating an archive of the filesystem root is unsupported.",
            )
        }

        let commonParent = commonParentDirectory(of: standardized)

        let evaluator = Exclusions.evaluator(for: exclusions)
        let collected = try standardized
            .filter { !evaluator.isExcluded(path: relativePath(from: commonParent, to: $0)) }
            .flatMap { try entries(for: $0, commonParent: commonParent, evaluator: evaluator, execution: execution) }

        return collected.sorted { $0.path < $1.path }
    }

    private static func entries(
        for sourceURL: URL,
        commonParent: URL,
        evaluator: Exclusions.Evaluator,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitArchiveEntry] {
        let resolved = sourceURL.standardizedFileURL
        let archiveRoot = relativePath(from: commonParent, to: resolved)
        let values = try resolved.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])

        if values.isSymbolicLink == true {
            return try symlinkEntries(
                resolved: resolved,
                archivePath: archiveRoot,
                containmentRoot: commonParent,
                execution: execution,
            )
        }

        if values.isRegularFile == true {
            return try [
                makeFileEntry(
                    url: resolved,
                    archivePath: archiveRoot,
                ),
            ]
        }

        guard values.isDirectory == true else {
            throw StdKitError.unsupportedOperation(
                "Unsupported file system item at \(resolved.lastPathComponent).",
            )
        }

        return try directoryEntries(
            resolved: resolved,
            archiveRoot: archiveRoot,
            evaluator: evaluator,
            execution: execution,
        )
    }

    private static func symlinkEntries(
        resolved: URL,
        archivePath: String,
        containmentRoot: URL,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitArchiveEntry] {
        switch execution.symlinkPolicy {
        case .reject:
            throw StdKitError.unsupportedOperation(
                "Symbolic links are not supported by the current Transform create workflow.",
            )

        case .skip:
            Logs.emit(
                "engine.symlink.skipped",
                category: .engine,
                level: .info,
                fields: ["name": .text(resolved.lastPathComponent)],
            )
            return []

        case .archiveAsFile:
            guard let entry = archiveLinkTargetAsFile(
                linkURL: resolved,
                archivePath: archivePath,
                containmentRoot: containmentRoot,
            ) else { return [] }

            return [entry]
        }
    }

    private static func directoryEntries(
        resolved: URL,
        archiveRoot: String,
        evaluator: Exclusions.Evaluator,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitArchiveEntry] {
        let rootMetadata = metadata(for: resolved)
        var output: [StdKitArchiveEntry] = [
            StdKitArchiveEntry(
                path: archiveRoot,
                kind: .directory,
                modificationTime: rootMetadata.modificationTime,
                mode: rootMetadata.mode,
            ),
        ]

        var enumerationOptions: FileManager.DirectoryEnumerationOptions = []
        if execution.packageDescendantsPolicy == .skip {
            enumerationOptions.insert(.skipsPackageDescendants)
        }

        let rootRealPath = StdKitExtractor.canonicalizedPath(resolved.path)
        guard
            let enumerator = FileManager.default.enumerator(
                at: resolved,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: enumerationOptions,

                errorHandler: { failed, error in
                    Logs.emit(
                        "engine.create.enumerationFailed",
                        category: .engine,
                        level: .notice,
                        message: error.localizedDescription,
                        fields: ["name": .text(failed.lastPathComponent)],
                    )
                    return true
                },
            )
        else {
            return output
        }

        while let next = enumerator.nextObject() as? URL {
            let nextValues = try next.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            ])

            let parentRealPath = StdKitExtractor.canonicalizedPath(next.deletingLastPathComponent().path)
            let leafPath = parentRealPath == "/"
                ? "/\(next.lastPathComponent)" : "\(parentRealPath)/\(next.lastPathComponent)"
            let innerRelativePath = Path(string: leafPath)
                .relative(to: Path(string: rootRealPath))
            let archivePath = "\(archiveRoot)/\(innerRelativePath)"

            guard !evaluator.isExcluded(path: archivePath) else {
                if nextValues.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            if nextValues.isSymbolicLink == true {
                try output.append(contentsOf: symlinkEntries(
                    resolved: next,
                    archivePath: archivePath,
                    containmentRoot: resolved,
                    execution: execution,
                ))
                continue
            }
            if nextValues.isDirectory == true {
                let nextMetadata = metadata(for: next)
                output.append(
                    StdKitArchiveEntry(
                        path: archivePath,
                        kind: .directory,
                        modificationTime: nextMetadata.modificationTime,
                        mode: nextMetadata.mode,
                    ),
                )
            } else if nextValues.isRegularFile == true {
                try output.append(makeFileEntry(
                    url: next,
                    archivePath: archivePath,
                ))
            } else {
                Logs.emit(
                    "engine.create.specialFileSkipped",
                    category: .engine,
                    level: .info,
                    fields: ["name": .text(next.lastPathComponent)],
                )
            }
        }

        return output
    }

    private static func archiveLinkTargetAsFile(
        linkURL: URL,
        archivePath: String,
        containmentRoot: URL,
    ) -> StdKitArchiveEntry? {
        let root = containmentRoot.standardizedFileURL
        var current = linkURL.standardizedFileURL

        for _ in 0 ..< symlinkHopLimit {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(
                atPath: current.path,
            ) else {
                guard StdKitExtractor.isContained(current.path, in: root.path),
                      (try? current.resourceValues(forKeys: [.isRegularFileKey]))?
                          .isRegularFile == true
                else { return nil }

                return try? makeFileEntry(url: current, archivePath: archivePath)
            }

            let next = URL(
                filePath: destination,
                directoryHint: .notDirectory,
                relativeTo: current.deletingLastPathComponent(),
            ).standardizedFileURL
            guard next.path != linkURL.path, StdKitExtractor.isContained(next.path, in: root.path)
            else { return nil }

            current = next
        }
        return nil
    }

    private static func makeFileEntry(
        url: URL,
        archivePath: String,
    ) throws -> StdKitArchiveEntry {
        let metadata = metadata(for: url)
        return try StdKitArchiveEntry(
            path: archivePath,
            kind: .file,
            content: url.fileContents(),
            modificationTime: metadata.modificationTime,
            mode: metadata.mode,
        )
    }

    private struct Metadata {
        var mode: UInt64?
        var modificationTime: UInt64?
    }

    private static func metadata(for url: URL) -> Metadata {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.fileSystemPath,
        ) else {
            return Metadata()
        }

        let mode = (attributes[.posixPermissions] as? Int).map(UInt64.init)
        let modificationTime = (attributes[.modificationDate] as? Date).map {
            UInt64(max(0, $0.timeIntervalSince1970))
        }
        return Metadata(mode: mode, modificationTime: modificationTime)
    }

    private static func commonParentDirectory(of urls: [URL]) -> URL {
        let parentComponents = urls.map { url in
            url.deletingLastPathComponent().pathComponents
        }
        guard var common = parentComponents.first, !common.isEmpty else {
            return URL(filePath: "/", directoryHint: .isDirectory, relativeTo: nil)
        }

        for components in parentComponents.dropFirst() {
            var index = 0
            while index < common.count,
                  index < components.count,
                  common[index] == components[index] {
                index += 1
            }
            common = Array(common.prefix(index))
        }

        let path = "/" + common.filter { $0 != "/" }.joined(separator: "/")
        return URL(filePath: path, directoryHint: .isDirectory, relativeTo: nil)
    }

    private static func relativePath(from base: URL, to url: URL) -> String {
        Path(string: url.fileSystemPath).relative(to: Path(string: base.path))
    }
}
