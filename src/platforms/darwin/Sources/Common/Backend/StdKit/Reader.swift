public import Foundation
import StdK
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
