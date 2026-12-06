public import Foundation
import Dx
import Substrate
import SwiftProtobuf

extension ReportKind {
    public var label: String {
        descriptor.label
    }

    var level: Level {
        descriptor.level
    }

    private struct Descriptor {
        let label: String
        let level: Level
    }

    private var descriptor: Descriptor {
        Self.descriptors[self] ?? Descriptor(label: "unspecified", level: .notice)
    }

    private static let descriptors: [ReportKind: Descriptor] = [
        .unspecified: Descriptor(label: "unspecified", level: .notice),
        .crash: Descriptor(label: "crash", level: .error),
        .hang: Descriptor(label: "hang", level: .error),
        .termination: Descriptor(label: "termination", level: .warning),
        .memory: Descriptor(label: "memory", level: .notice),
        .metric: Descriptor(label: "metric", level: .notice),
        .note: Descriptor(label: "note", level: .notice),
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

    func body() -> ReportBody? {
        let url = directory.appending(path: ReportCatalog.bodyFileName, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }

        return try? ReportBody(serializedBytes: data)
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
        StaleFiles.remove(
            in: root,
            matchingPrefix: stagingPrefix,
            olderThan: Date(timeIntervalSinceNow: -stagingLifetime),
            directoriesOnly: true,
            includingHidden: true,
        )
        let staging = root.appending(
            path: "\(stagingPrefix)\(UUID().uuidString)",
            directoryHint: .isDirectory,
        )
        try DiagnosticsContainer.ensure(staging)
        let document = ReportDocument(
            kind: kind,
            capturedAt: capturedAt,
            process: process,
            source: source,
            summary: summary,
        )
        do {
            return try land(staging, document: document, body: body)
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
        let document = ReportDocument(
            kind: kind,
            capturedAt: capturedAt,
            process: process,
            source: source,
            summary: summary,
        )
        return try? land(draft, document: document, body: body)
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

    private static func land(
        _ directory: URL,
        document: ReportDocument,
        body: ReportBody?,
    ) throws -> ReportEntry {
        try write(document: document, body: body, to: directory)
        let identifier = "\(FileTimestamp.makeUnique())-\(document.kind.label)-\(UUID().uuidString.prefix(8))"
        let destination = root.appending(path: identifier, directoryHint: .isDirectory)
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
        try document.writeAtomically(
            to: directory.appending(path: documentFileName, directoryHint: .notDirectory),
        )
        if let body {
            try body.writeAtomically(
                to: directory.appending(path: bodyFileName, directoryHint: .notDirectory),
            )
        }
    }

    private static func entry(at directory: URL) -> ReportEntry? {
        guard let document = try? ReportDocument(
            serializedBytesAt: directory.appending(path: documentFileName, directoryHint: .notDirectory),
        ), document.schemaVersion <= schemaVersion else { return nil }

        return ReportEntry(id: directory.lastPathComponent, directory: directory, document: document)
    }

    private static func prune() {
        var entries = all().map { ($0, FileTree.byteCount(of: $0.directory)) }
        var total = entries.reduce(0) { $0 + $1.1 }

        while entries.count > maximumReports || total > maximumTotalBytes, entries.count > 1 {
            guard let (entry, bytes) = entries.popLast() else { break }

            delete(entry)
            total -= bytes
        }
    }
}
