public import Foundation
import Macros
import Substrate

@MemberwiseInit
public struct SupportReport: Equatable, Sendable {
    public var url: URL
    public var subject: String
    public var recipients: [String]
    public var body: String
}

@MemberwiseInit
public struct SupportReportSnapshot: Sendable {
    @MemberwiseInit
    public struct Row: Sendable {
        public var key: String
        public var value: String
    }

    @MemberwiseInit
    public struct Chapter: Sendable {
        public var title: String
        public var rows: [SupportReportSnapshot.Row]
    }

    public var generatedAt: Date
    public var chapters: [Chapter]
}

enum SupportReportCollector {
    static func collect() async throws -> SupportReportSnapshot {
        var chapters: [SupportReportSnapshot.Chapter] = [
            appChapter(),
            systemChapter(),
            preferencesChapter(),
            reportsChapter(),
            statisticsChapter(),
        ]
        if let logs = try await logsChapter() {
            chapters.append(logs)
        }
        return SupportReportSnapshot(generatedAt: Date(), chapters: chapters)
    }

    private static func appChapter() -> SupportReportSnapshot.Chapter {
        let process = ProcessIdentity.current
        return SupportReportSnapshot.Chapter(title: "App", rows: [
            SupportReportSnapshot.Row(key: "Name", value: process.name),
            SupportReportSnapshot.Row(key: "Bundle ID", value: process.bundleID),
            SupportReportSnapshot.Row(key: "Version", value: process.version),
            SupportReportSnapshot.Row(key: "Build", value: process.buildVersion),
            SupportReportSnapshot.Row(key: "OS", value: process.osVersion),
        ])
    }

    private static func systemChapter() -> SupportReportSnapshot.Chapter {
        let process = ProcessInfo.processInfo
        return SupportReportSnapshot.Chapter(title: "System", rows: [
            SupportReportSnapshot.Row(key: "Model", value: deviceModel()),
            SupportReportSnapshot.Row(key: "Locale", value: Locale.current.identifier),
            SupportReportSnapshot.Row(key: "Time zone", value: TimeZone.current.identifier),
            SupportReportSnapshot.Row(key: "Memory", value: formattedBytes(Int64(clamping: process.physicalMemory))),
            SupportReportSnapshot.Row(
                key: "Uptime",
                value: Duration.seconds(process.systemUptime).formatted(
                    .units(allowed: [.days, .hours, .minutes], width: .abbreviated),
                ),
            ),
        ])
    }

    private static func preferencesChapter() -> SupportReportSnapshot.Chapter {
        let preferences = DiagnosticsPreferences.shared
        return SupportReportSnapshot.Chapter(title: "Diagnostics Preferences", rows: [
            SupportReportSnapshot.Row(key: "Collect crash reports", value: String(preferences.collectCrashReports)),
            SupportReportSnapshot.Row(key: "Include logs in export", value: String(preferences.includeLogsInExport)),
            SupportReportSnapshot.Row(key: "Log export window", value: "\(preferences.logExportWindowHours) hours"),
        ])
    }

    private static func reportsChapter() -> SupportReportSnapshot.Chapter {
        let rows = ReportCatalog.all().map { report in
            SupportReportSnapshot.Row(
                key: report.id,
                value: [
                    report.kind.label,
                    report.document.summary,
                    formattedBytes(Int64(clamping: FileTree.byteCount(of: report.directory))),
                ].joined(separator: ", "),
            )
        }
        return SupportReportSnapshot.Chapter(
            title: "Reports",
            rows: rows.isEmpty ? [SupportReportSnapshot.Row(key: "Status", value: "No reports on this device.")] : rows,
        )
    }

    private static func statisticsChapter() -> SupportReportSnapshot.Chapter {
        let statistics = Log.shared.statistics()
        var rows: [SupportReportSnapshot.Row] = [
            SupportReportSnapshot.Row(key: "Events emitted", value: String(statistics.events.emitted)),
            SupportReportSnapshot.Row(key: "Errors", value: String(statistics.events.errors)),
        ]
        rows += statistics.events.byLevel
            .sorted { $0.key < $1.key }
            .map { SupportReportSnapshot.Row(key: "Level \($0.key)", value: String($0.value)) }
        rows += statistics.meters.counters
            .map { SupportReportSnapshot.Row(key: "Counter \($0.name)", value: String($0.value)) }
        rows += statistics.meters.timers
            .map { SupportReportSnapshot.Row(key: "Timer \($0.name)", value: "\($0.count) samples, \($0.totalSeconds) s total") }
        return SupportReportSnapshot.Chapter(title: "Statistics", rows: rows)
    }

    private static func logsChapter() async throws -> SupportReportSnapshot.Chapter? {
        let temporary = Temporary.directory()
            .appending(
                path: "SupportReport-\(UUID().uuidString).json",
                directoryHint: .notDirectory,
            )
        defer { FileTree.remove(temporary) }

        try await LogPersistence.export(to: temporary)
        let size = FileTree.byteCount(ofFile: temporary)
        guard size > 0 else { return nil }

        let cap = Int(clamping: LogPersistence.maximumExportBytes)
        let truncated = cap > 0 && size > cap
        guard let handle = try? FileHandle(forReadingFrom: temporary) else { return nil }

        defer { try? handle.close() }
        if truncated {
            try? handle.seek(toOffset: UInt64(size - cap))
        }
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
        if truncated, !lines.isEmpty {
            lines.removeFirst()
        }

        return SupportReportSnapshot.Chapter(
            title: "Recent Logs",
            rows: [SupportReportSnapshot.Row(key: "Log entries", value: lines.joined(separator: "\n"))],
        )
    }

    private static func formattedBytes(_ count: Int64) -> String {
        ArchiveEntryFormat.byteCount(UInt64(max(0, count)))
    }

    private static func deviceModel() -> String {
        #if canImport(Darwin)
            var name = utsname()
            unsafe uname(&name)
            let capacity = MemoryLayout.size(ofValue: name.machine)
            let model = withUnsafePointer(to: &name.machine) { pointer in
                unsafe pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { cString in
                    unsafe String(cString: cString)
                }
            }
            return model.isEmpty ? "Unknown" : model
        #else
            return "Unknown"
        #endif
    }
}

public enum SupportReportBuilder {
    public static let reportFileName = "Transform-diagnostics-report.html"

    public static func build() async throws -> SupportReport {
        let snapshot = try await SupportReportCollector.collect()
        let process = ProcessIdentity.current
        let filtered = snapshot.scrubbed()
        let html = SupportReportDocument.render(filtered)

        let directory = Temporary.directory()
            .appending(path: "settings.support", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: reportFileName, directoryHint: .notDirectory)
        try html.write(to: url, atomically: true, encoding: .utf8)

        Logs.emit(
            "diagnostics.support.built",
            category: .diagnostics,
            fields: ["chapters": .integer(Int64(filtered.chapters.count))],
        )

        return SupportReport(
            url: url,
            subject: "Transform \(process.version) (\(process.buildVersion)), \(process.osVersion)",
            recipients: supportEmail().map { [$0] } ?? [],
            body: LocalizationTable.string("diagnostics.supportBody"),
        )
    }

    public static func supportEmail() -> String? {
        (Bundle.main.object(forInfoDictionaryKey: "TransformSupportEmail") as? String)
            .flatMap { $0.contains("@") ? $0 : nil }
    }
}

extension SupportReportSnapshot {
    func scrubbed() -> Self {
        var copy = self
        copy.chapters = chapters.map { chapter in
            var chapter = chapter
            chapter.rows = chapter.rows.map {
                Self.Row(key: $0.key, value: Redactor.scrub($0.value))
            }
            return chapter
        }
        return copy
    }
}
