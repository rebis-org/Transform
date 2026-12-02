public import Backend
public import Foundation
import Macros

@Client
public struct ArchiveBackendClient: Sendable {
    public var loadCapabilities: @Sendable () throws -> Capabilities
    public var listArchive:
        @Sendable (_ format: Format, _ sourceURL: URL, _ password: String?) throws -> [StdKitListedEntry]
    public var execute:
        @Sendable (
            _ operation: ArchiveOperation,
            _ progress: TaskProgressHandler?,
            _ pauseGate: PauseGate?,
        ) async throws -> ArchiveOperationOutput
    public var probeFormat: @Sendable (_ sourceURL: URL) throws -> Format?
    public var editArchive:
        @Sendable (
            _ format: Format, _ sourceURL: URL, _ password: String?, _ edits: [ArchiveEdit],
        ) async throws -> [StdKitListedEntry]
}

extension ArchiveBackendClient {
    public static let liveValue = Self(
        loadCapabilities: {
            try CapabilityProbe().characterizeCurrentBackend()
        },
        listArchive: { format, sourceURL, password in
            try ArchiveLoader.list(at: sourceURL, format: format, password: password, execution: .shared)
        },
        execute: { operation, progress, pauseGate in
            switch operation.kind {
            case .archive:
                return try await executeArchive(
                    format: operation.format,
                    sources: operation.sources,
                    destination: operation.destination,
                    options: operation.options,
                    execution: operation.execution.applying(to: .shared),
                    progress: progress,
                )

            case .unarchive:
                let source = try Self.singleSource(operation)

                return try await executeUnarchive(
                    format: operation.format,
                    source: source,
                    destination: operation.destination,
                    options: operation.options,
                    execution: operation.execution.applying(to: .shared),
                    progress: progress,
                    pauseGate: pauseGate,
                )

            case .compress:
                let source = try Self.singleSource(operation)

                return try await executeCompress(
                    format: operation.format,
                    source: source,
                    destination: operation.destination,
                    options: operation.options,
                    execution: operation.execution.applying(to: .shared),
                    progress: progress,
                )

            case .decompress:
                let source = try Self.singleSource(operation)

                let output = try await executeDecompress(
                    format: operation.format,
                    source: source,
                    destination: operation.destination,
                    options: operation.options,
                    execution: operation.execution.applying(to: .shared),
                    progress: progress,
                )
                return ArchiveOperationOutput(destination: output, revealURLs: [output])
            }
        },
        probeFormat: { sourceURL in
            try ArchiveLoader.detect(at: sourceURL)
        },
        editArchive: { format, sourceURL, password, edits in
            try await withScopedAccess(to: [sourceURL]) {
                let rewritten = try Bookmarks.shared.coordinatedRead(at: sourceURL) { source in
                    try ArchiveEditing.apply(
                        edits,
                        to: source.archiveInputData(execution: StdKitExecutionPreferences.shared),
                        password: password,
                        provider: StdKitExecutionPreferences.shared.provider,
                    )
                }
                try Emission.write(rewritten, to: sourceURL)

                return try StdKitClient().listArchive(
                    format,
                    sourceData: rewritten,
                    password: password,
                    execution: StdKitExecutionPreferences.shared,
                )
            }
        },
    )
}

extension ArchiveBackendClient {
    public static let testValue = Self(
        loadCapabilities: { Capabilities(formats: []) },
        listArchive: { _, _, _ in [] },
        execute: { _, _, _ in throw ClientFailure.unavailable },
        probeFormat: { _ in nil },
        editArchive: { _, _, _, _ in [] },
    )
}

extension ArchiveBackendClient {
    public func gatingPaidFormats(isPaid: @escaping @Sendable () -> Bool) -> Self {
        let base = self
        return Self(
            loadCapabilities: {
                try base.loadCapabilities().gatingPaidFormats(isPaid: isPaid())
            },
            listArchive: { format, sourceURL, password in
                try Self.checkWorkflow(.browseArchive, format: format, isPaid: isPaid)
                return try base.listArchive(format, sourceURL, password)
            },
            execute: { operation, progress, pauseGate in
                try Self.checkWorkflow(operation.kind.workflow, format: operation.format, isPaid: isPaid)
                return try await base.execute(operation, progress, pauseGate)
            },
            probeFormat: base.probeFormat,
        ) { format, sourceURL, password, edits in
            try Self.checkWorkflow(.browseArchive, format: format, isPaid: isPaid)
            return try await base.editArchive(format, sourceURL, password, edits)
        }
    }

    private static func singleSource(_ operation: ArchiveOperation) throws -> URL {
        guard let source = operation.sources.first else {
            throw StdKitError.invalidCall("\(operation.kind.rawValue) needs a source.")
        }

        return source
    }

    private static func checkWorkflow(
        _ workflow: Workflow,
        format: Format,
        isPaid: @Sendable () -> Bool,
    ) throws {
        if Capabilities.paidWorkflows[format]?.contains(workflow) == true, !isPaid() {
            throw ClientFailure.unavailable
        }
    }
}

private struct ResolvedZstd {
    var options: StdKitZstdCompressionOptions

    var contentBytes: UInt64?
}

private func resolvedZstd(
    _ options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
) throws -> ResolvedZstd {
    guard let training = options.zstdDictionaryTraining else {
        return ResolvedZstd(options: options.zstd, contentBytes: nil)
    }

    let corpus = try Bookmarks.shared.coordinatedRead(at: training.corpus) { scoped in
        try scoped.archiveInputData(execution: execution)
    }
    let client = StdKitClient()
    var zstd = options.zstd
    zstd.dictionary = try client.trainDictionary(
        corpus: corpus,
        sampleSize: training.sampleSize,
        dictionarySize: training.dictionarySize,
        resourceLimit: options.resourceLimit,
        execution: execution,
    )
    let content = try client.dictionaryContent(
        of: zstd.dictionary,
        resourceLimit: options.resourceLimit,
        execution: execution,
    )
    return ResolvedZstd(options: zstd, contentBytes: UInt64(content.count))
}

private func executeArchive(
    format: Format,
    sources: [URL],
    destination: URL,
    options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
    progress: TaskProgressHandler?,
) async throws -> ArchiveOperationOutput {
    for source in sources {
        Bookmarks.shared.materialize(at: source)
    }
    return try await withScopedAccess(to: [destination]) {
        try await withScopedAccess(to: sources) {
            let volumeSize = options.volumeSize ?? 0
            let zstd = try resolvedZstd(options, execution: execution)
            let client = StdKitClient()

            let parts = try client.createArchiveParts(
                format,
                sourceURLs: sources,
                store: options.zipStore,
                flate: options.flate,
                encryption: options.encryption,
                exclusions: options.allExclusionRules,
                sevenZip: options.sevenZip,
                zipComment: options.zipComment,
                zipDataDescriptor: options.zipDataDescriptor ?? false,
                gzipMetadata: options.gzipMetadata,
                zstd: zstd.options,
                lzma: options.lzma,
                xz: options.xz,
                bzip2: options.bzip2,
                brotli: options.effectiveBrotli,
                rar: options.effectiveRAR,
                usesPlanningBound: options.usePlanningBound,
                resourceLimit: options.resourceLimit,
                volumeSize: volumeSize,
                execution: execution,
            )

            let revealURLs = volumeSize > 0
                ? try ArchiveParts.urls(destination: destination, format: format, count: parts.count)
                : [destination]
            for (part, url) in zip(parts, revealURLs) {
                try Emission.write(part, to: url)
            }

            let produced = parts.reduce(UInt64(0)) { $0.addingClamped(UInt64($1.count)) }
            progress?(TaskProgressReport(bytesProcessed: produced, totalBytes: produced))
            return ArchiveOperationOutput(
                destination: destination,
                revealURLs: revealURLs,
                dictionaryContentBytes: zstd.contentBytes,
            )
        }
    }
}

private func executeUnarchive(
    format: Format,
    source: URL,
    destination: URL,
    options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
    progress: TaskProgressHandler?,
    pauseGate: PauseGate?,
) async throws -> ArchiveOperationOutput {
    try await withScopedAccess(to: [destination]) {
        try Bookmarks.shared.coordinatedRead(at: source) { source in
            let password = options.zipExtraction.password ?? options.encryption?.password
            let listed = try StdKitClient().listArchive(
                format, sourceURL: source, password: password, execution: execution,
            )

            let totalBytes = listed.reduce(UInt64?.some(0)) { $0.addingClamped($1.size) }
            progress?(TaskProgressReport(bytesProcessed: 0, totalBytes: totalBytes))
            var zipOptions = options.zipExtraction
            if zipOptions.password == nil, let password, !password.isEmpty {
                zipOptions.password = password
            }
            let pauseAwareContinue: @Sendable () -> Bool = {
                pauseGate?.waitWhilePaused { Task.isCancelled } ?? !Task.isCancelled
            }

            let forwardProgress: TaskProgressHandler = { report in
                progress?(
                    TaskProgressReport(
                        bytesProcessed: report.bytesProcessed,
                        totalBytes: report.totalBytes ?? totalBytes,
                        entryName: report.entryName,
                    ),
                )
            }

            let target = ExtractionLayout.destination(
                destination,
                archive: source,
                entries: listed,
                exclusions: options.allExclusionRules,
            )
            let outcome = try StdKitExtractor().extract(
                archiveURL: source,
                format: format,
                to: target,
                zip: zipOptions,
                tar: options.tarExtraction,
                decompression: options.decompression,
                password: password,
                skipsUnreadable: options.skipsUnreadableEntries ?? false,
                shouldContinue: pauseAwareContinue,
                progress: forwardProgress,
                inheritsQuarantine: options.inheritsQuarantine,
                exclusions: options.allExclusionRules,
                resourceLimit: options.resourceLimit,
                execution: execution,
            )

            let reveals = ExtractionReveal.topLevelURLs(for: outcome.writtenURLs, in: outcome.destination)

            var warnings = outcome.nameConflicts.map {
                #localized("task.warning.renamedEntry", $0.entryPath, $0.writtenAsPath)
            }

            if outcome.skippedUnreadableCount > 0 {
                warnings.append(
                    #localized("task.warning.skippedEncryptedCount", outcome.skippedUnreadableCount),
                )
                warnings += outcome.skippedUnreadablePaths.map {
                    #localized("task.warning.skippedEncryptedEntry", $0)
                }
            }
            return ArchiveOperationOutput(
                destination: outcome.destination,
                revealURLs: reveals,
                warnings: warnings,
            )
        }
    }
}

private func executeCompress(
    format: Format,
    source: URL,
    destination: URL,
    options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
    progress: TaskProgressHandler?,
) async throws -> ArchiveOperationOutput {
    if execution.transport == .session, let pair = SessionRoute.pair(for: format, compressing: true) {
        try await executeSession(
            pair,
            source: source,
            destination: destination,
            options: options,
            execution: execution,
            progress: progress,
            context: "compress \(format.rawValue)",
        )
        return ArchiveOperationOutput(destination: destination, revealURLs: [destination])
    }
    let zstd = try resolvedZstd(options, execution: execution)
    let written = try await executeSingleSourceWrite(source: source, destination: destination, progress: progress) {
        try StdKitClient().compressFile(
            format,
            sourceURL: $0,
            flate: options.flate,
            gzipMetadata: options.gzipMetadata,
            zstd: zstd.options,
            lzma: options.lzma,
            xz: options.xz,
            bzip2: options.bzip2,
            lz4: options.lz4,
            brotli: options.effectiveBrotli,
            ppmd: options.ppmd,
            bcj: options.bcj,
            delta: options.delta,
            usesPlanningBound: options.usePlanningBound,
            resourceLimit: options.resourceLimit,
            execution: execution,
        )
    }
    return ArchiveOperationOutput(
        destination: written,
        revealURLs: [written],
        dictionaryContentBytes: zstd.contentBytes,
    )
}

private enum SessionRoute {
    private static let pairs: [Format: (compress: StdKitSessionPair?, decompress: StdKitSessionPair?)] = {
        func pair(_ component: String, _ verb: SessionVerb) -> StdKitSessionPair {
            StdKitSessionPair(component: component, verb: verb)
        }

        return [
            .gzip: (pair("gzip", .encode), pair("gzip", .decode)),
            .deflate: (pair("deflate", .encode), pair("deflate", .decode)),
            .zlib: (pair("zlib", .encode), pair("zlib", .decode)),
            .lz4: (nil, pair("lz4", .decode)),
            .brotli: (nil, pair("brotli", .decode)),
        ]
    }()

    static func pair(for format: Format, compressing: Bool) -> StdKitSessionPair? {
        guard let route = pairs[format] else { return nil }

        return compressing ? route.compress : route.decompress
    }
}

private func executeDecompress(
    format: Format,
    source: URL,
    destination: URL,
    options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
    progress: TaskProgressHandler?,
) async throws -> URL {
    if execution.transport == .session, let pair = SessionRoute.pair(for: format, compressing: false) {
        try await executeSession(
            pair,
            source: source,
            destination: destination,
            options: options,
            execution: execution,
            progress: progress,
            context: "decompress \(format.rawValue)",
        )
        return destination
    }
    return try await executeSingleSourceWrite(source: source, destination: destination, progress: progress) {
        try StdKitClient().decompressFile(
            format,
            sourceURL: $0,
            decompression: options.decompression,
            resourceLimit: options.resourceLimit,
            execution: execution,
        )
    }
}

private func executeSession(
    _ pair: StdKitSessionPair,
    source: URL,
    destination: URL,
    options: ArchiveOperationOptions,
    execution: StdKitExecutionPreferences,
    progress: TaskProgressHandler?,
    context: String,
) async throws {
    let limit = options.resourceLimit > 0
        ? options.resourceLimit
        : execution.maxOutputAllocation
    try await withScopedAccess(to: [destination]) {
        try Bookmarks.shared.coordinatedRead(at: source) { scopedSource in
            let produced = try StdKitSession.stream(
                pair,
                source: scopedSource,
                destination: destination,
                maxOutput: limit,
                provider: execution.provider,
                context: context,
            )

            progress?(TaskProgressReport(bytesProcessed: produced, totalBytes: produced))
        }
    }
}

private func executeSingleSourceWrite(
    source: URL,
    destination: URL,
    progress: TaskProgressHandler?,
    produce: @escaping @Sendable (URL) throws -> Data,
) async throws -> URL {
    try await withScopedAccess(to: [destination]) {
        try Bookmarks.shared.coordinatedRead(at: source) { source in
            let data = try produce(source)
            try Emission.write(data, to: destination)

            let produced = UInt64(data.count)
            progress?(TaskProgressReport(bytesProcessed: produced, totalBytes: produced))
            return destination
        }
    }
}

private func withScopedAccess<T>(
    to urls: [URL],
    perform: () async throws -> T,
) async rethrows -> T {
    func recurse(index: Int) async throws -> T {
        guard index < urls.count else {
            return try await perform()
        }

        return try await Bookmarks.shared.access(url: urls[index]) {
            try await recurse(index: index + 1)
        }
    }
    return try await recurse(index: 0)
}
