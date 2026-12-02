public import Foundation
import Dx
import Substrate
import SwiftProtobuf

extension URL {
    func file(_ component: String) -> URL {
        appending(path: component, directoryHint: .notDirectory)
    }

    func folder(_ component: String) -> URL {
        appending(path: component, directoryHint: .isDirectory)
    }
}

enum FileTree {
    static func entries(in directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: .skipsHiddenFiles,
        )) ?? []
    }

    static func directories(in directory: URL) -> [URL] {
        entries(in: directory).filter(\.hasDirectoryPath)
    }

    static func files(in directory: URL, withExtension pathExtension: String? = nil) -> [URL] {
        entries(in: directory).filter {
            !$0.hasDirectoryPath && (pathExtension == nil || $0.pathExtension == pathExtension)
        }
    }

    static func byteCount(of directory: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
        ) else { return 0 }

        var total = 0
        for case let file as URL in enumerator {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return total
    }

    static func byteCount(ofFile url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    static func read<Value: SwiftProtobuf.Message>(_: Value.Type, at url: URL) -> Value? {
        try? Value(serializedBytesAt: url)
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

struct InstallGate: Sendable {
    private let claimed = Locked(false)

    var isClaimed: Bool {
        claimed.withLock { $0 }
    }

    func claim() -> Bool {
        claimed.withLock { claimed in
            guard !claimed else { return false }

            claimed = true
            return true
        }
    }

    func release() -> Bool {
        claimed.withLock { claimed in
            guard claimed else { return false }

            claimed = false
            return true
        }
    }
}

extension ReportKind {
    public var label: String {
        descriptor?.label ?? "unspecified"
    }

    var level: Level {
        descriptor?.level ?? .notice
    }

    private var descriptor: Descriptor? {
        Self.descriptors[self]
    }

    private struct Descriptor {
        let label: String
        let level: Level
    }

    private static let descriptors: [ReportKind: Descriptor] = [
        .crash: Descriptor(label: "crash", level: .error),
        .hang: Descriptor(label: "hang", level: .error),
        .termination: Descriptor(label: "termination", level: .warning),
        .memory: Descriptor(label: "memory", level: .notice),
        .metric: Descriptor(label: "metric", level: .notice),
        .note: Descriptor(label: "note", level: .notice),
        .unspecified: Descriptor(label: "unspecified", level: .notice),
    ]
}

extension ReportDocument {
    public init(
        kind: ReportKind,
        capturedAt: Date,
        process: ProcessIdentity,
        source: String,
        summary: String,
    ) {
        self.init()
        schemaVersion = ReportCatalog.schemaVersion
        self.kind = kind
        self.capturedAt = .init(date: capturedAt)
        self.process = process
        self.source = source
        self.summary = summary
    }

    public var date: Date {
        capturedAt.date
    }
}

public struct ReportEntry: Identifiable, Sendable {
    public let id: String
    public let directory: URL
    public let document: ReportDocument

    public var kind: ReportKind {
        document.kind
    }

    public var date: Date {
        document.date
    }

    var byteCount: Int {
        FileTree.byteCount(of: directory)
    }

    func body() -> ReportBody? {
        FileTree.read(ReportBody.self, at: directory.file(ReportCatalog.bodyFileName))
    }
}

public enum ReportCatalog {
    public static let schemaVersion: UInt32 = 2
    public static let documentFileName = "report.binpb"
    public static let bodyFileName = "body.binpb"
    public static let maximumReports = 24
    public static let maximumTotalBytes = 24 << 20

    private static let stagingPrefix = ".staging-"
    private static let stagingLifetime: TimeInterval = 24 * 60 * 60

    public static var root: URL {
        DiagnosticsContainer.directory("reports")
    }

    public static func create(
        kind: ReportKind,
        source: String,
        summary: String,
        process: ProcessIdentity = .current,
        capturedAt: Date = Date(),
        body: ReportBody? = nil,
    ) throws -> ReportEntry {
        sweepStaging()
        let staging = root.folder("\(stagingPrefix)\(UUID().uuidString)")
        try DiagnosticsContainer.ensure(staging)
        do {
            return try land(
                staging,
                document: document(
                    kind: kind,
                    source: source,
                    summary: summary,
                    process: process,
                    capturedAt: capturedAt,
                ),
                body: body,
            )
        } catch {
            FileTree.remove(staging)
            throw error
        }
    }

    public static func adopt(
        directory draft: URL,
        kind: ReportKind,
        source: String,
        summary: String,
        process: ProcessIdentity,
        capturedAt: Date,
        body: ReportBody? = nil,
    ) -> ReportEntry? {
        try? land(
            draft,
            document: document(
                kind: kind,
                source: source,
                summary: summary,
                process: process,
                capturedAt: capturedAt,
            ),
            body: body,
        )
    }

    public static func all() -> [ReportEntry] {
        FileTree.directories(in: root)
            .compactMap(entry(at:))
            .sorted { $0.date > $1.date }
    }

    public static func reports(of kinds: Set<ReportKind>) -> [ReportEntry] {
        all().filter { kinds.contains($0.kind) }
    }

    public static func delete(_ entry: ReportEntry) {
        FileTree.remove(entry.directory)
    }

    private static func document(
        kind: ReportKind,
        source: String,
        summary: String,
        process: ProcessIdentity,
        capturedAt: Date,
    ) -> ReportDocument {
        ReportDocument(
            kind: kind,
            capturedAt: capturedAt,
            process: process,
            source: source,
            summary: summary,
        )
    }

    private static func sweepStaging() {
        StaleFiles.remove(
            in: root,
            matchingPrefix: stagingPrefix,
            olderThan: Date(timeIntervalSinceNow: -stagingLifetime),
            directoriesOnly: true,
            includingHidden: true,
        )
    }

    private static func land(
        _ directory: URL,
        document: ReportDocument,
        body: ReportBody?,
    ) throws -> ReportEntry {
        try write(document: document, body: body, to: directory)
        let identifier = "\(FileTimestamp.makeUnique())-\(document.kind.label)-\(UUID().uuidString.prefix(8))"
        let destination = root.folder(identifier)
        try DiagnosticsContainer.ensure(root)
        try FileManager.default.moveItem(at: directory, to: destination)
        prune()
        let entry = ReportEntry(id: identifier, directory: destination, document: document)
        Logs.emit(
            "diagnostics.report.recorded",
            category: .diagnostics,
            level: document.kind.level,
            fields: [
                "kind": .text(document.kind.label),
                "source": .text(document.source),
            ],
        )
        return entry
    }

    private static func write(
        document: ReportDocument,
        body: ReportBody?,
        to directory: URL,
    ) throws {
        try document.writeAtomically(to: directory.file(documentFileName))
        if let body {
            try body.writeAtomically(to: directory.file(bodyFileName))
        }
    }

    private static func entry(at directory: URL) -> ReportEntry? {
        guard let document = FileTree.read(ReportDocument.self, at: directory.file(documentFileName)),
              document.schemaVersion == schemaVersion
        else { return nil }

        return ReportEntry(id: directory.lastPathComponent, directory: directory, document: document)
    }

    private static func prune() {
        var entries = all().map { ($0, $0.byteCount) }
        var total = entries.reduce(0) { $0 + $1.1 }

        while entries.count > maximumReports || total > maximumTotalBytes, entries.count > 1 {
            guard let (entry, bytes) = entries.popLast() else { break }

            delete(entry)
            total -= bytes
        }
    }
}
