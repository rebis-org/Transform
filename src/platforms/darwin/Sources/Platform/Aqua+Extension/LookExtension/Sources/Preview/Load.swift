import Backend
import Foundation

struct Preview: Sendable {
    let url: URL
    let format: Format
    let data: Data
    let quarantine: Quarantine.Mark?
    let entries: [Listing.Row]
}

enum PreviewError: Error, DescribedError, ErrorChain {
    case unsupportedFormat
    case archiveExceedsSizeLimit
    case loadTimedOut
    case nestedUnsupported(String)
}

struct Loader {
    struct Container: Sendable {
        var format: Format
        var data: Data
        var ordinal: UInt64
        var size: UInt64?
    }

    private let reader = EntryReader()

    func load(url: URL, preferences: LookExtensionPreferences) async throws -> Preview {
        try await Logs.withSpan("look.load", category: .extensions) { _ in
            let prepared = try await Tasks.detached("look.load.prepare", priority: .userInitiated) { [url, preferences] in
                guard let format = try ArchiveLoader.detect(at: url) else {
                    throw PreviewError.unsupportedFormat
                }

                let execution = StdKitExecutionPreferences.shared
                let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(UInt64.init)
                if let fileSize, Self.exceedsCeiling(fileSize, execution: execution, preferences: preferences) {
                    throw PreviewError.archiveExceedsSizeLimit
                }

                let sourceData: Data = if preferences.previewLoadTimeoutSeconds > 0 {
                    try await Self.readData(
                        from: url,
                        timeout: preferences.previewLoadTimeoutSeconds,
                        execution: execution,
                    )
                } else {
                    try ArchiveLoader.read(at: url, execution: execution)
                }

                let quarantine: Quarantine.Mark? = SecurityPreferences.inheritsQuarantine()
                    ? Quarantine.mark(at: url)
                    : nil

                return (format, sourceData, quarantine)
            }.value
            let (format, sourceData, quarantine) = prepared

            let listed = try await Tasks.detached("look.load.list", priority: .userInitiated) { [format, sourceData] in
                try StdKitClient().listArchive(
                    format,
                    sourceData: sourceData,
                    execution: StdKitExecutionPreferences.shared,
                )
            }.value
            let entries = listed.enumerated().map {
                Listing.Row(entry: $0.element, ordinal: UInt64($0.offset))
            }

            return Preview(
                url: url,
                format: format,
                data: sourceData,
                quarantine: quarantine,
                entries: entries,
            )
        }
    }

    func loadNestedArchive(
        node: Node,
        nestedFormat: Format,
        container: Container,
        drillDownFormats: [String],
    ) throws -> Node {
        let client = StdKitClient()
        let execution = StdKitExecutionPreferences.shared
        let payload = try reader(
            EntrySource(
                format: container.format,
                data: container.data,
                ordinal: container.ordinal,
                expectedSize: container.size,
            ),
            context: "nested archive drill-down",
        )
        let (listableData, contentFormat) = try Self.listableArchiveData(
            payload: payload,
            fileFormat: nestedFormat,
            drillDownFormats: drillDownFormats,
            using: client,
            execution: execution,
        )
        let nestedEntries = try client.listArchive(
            contentFormat,
            sourceData: listableData,
            execution: execution,
        )
        let listed = nestedEntries.enumerated().map {
            Listing.Row(entry: $0.element, ordinal: UInt64($0.offset))
        }
        var completedNode = node
        completedNode.children = Listing(
            from: listed,
            containerArchiveData: listableData,
            containerArchiveFormat: contentFormat,
        ).nodes()
        return completedNode
    }

    private static func listableArchiveData(
        payload: Data,
        fileFormat: Format,
        drillDownFormats: [String],
        using client: StdKitClient,
        execution: StdKitExecutionPreferences,
    ) throws -> (data: Data, format: Format) {
        let allowed = Set(drillDownFormats.map { $0.lowercased() })
        guard allowed.contains(fileFormat.rawValue.lowercased()) else {
            throw PreviewError.nestedUnsupported(fileFormat.rawValue)
        }

        switch fileFormat {
        case .tgz:
            let tarData = try client.decode(
                payload: payload,
                codec: .flate,
                container: StdKitFlateContainer.gzip.rawValue,
                execution: execution,
            )
            return (tarData, .tar)

        case .tar, .zip:
            return (payload, fileFormat)

        default:
            throw PreviewError.nestedUnsupported(fileFormat.rawValue)
        }
    }

    static func exceedsCeiling(
        _ fileSize: UInt64,
        execution: StdKitExecutionPreferences,
        preferences: LookExtensionPreferences,
    ) -> Bool {
        if execution.maxArchiveInputBytes > 0, fileSize > execution.maxArchiveInputBytes {
            return true
        }
        return preferences.maxPreviewArchiveSize > 0 && fileSize > preferences.maxPreviewArchiveSize
    }

    private static func readData(
        from url: URL,
        timeout: Double,
        execution: StdKitExecutionPreferences,
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            let race = Race()
            let read = Tasks.detached("look.load.read", priority: .userInitiated) {
                do {
                    let data = try ArchiveLoader.read(at: url, execution: execution)
                    if await race.tryFinish() {
                        continuation.resume(returning: data)
                    }
                } catch {
                    if await race.tryFinish() {
                        continuation.resume(throwing: error)
                    }
                }
            }
            Tasks.detached("look.load.timeout", priority: .utility) {
                try? await Task.sleep(for: .seconds(timeout))
                guard await race.tryFinish() else { return }

                read.cancel()
                continuation.resume(throwing: PreviewError.loadTimedOut)
            }
        }
    }
}

private actor Race {
    private var finished = false

    func tryFinish() -> Bool {
        guard !finished else { return false }

        finished = true
        return true
    }
}
