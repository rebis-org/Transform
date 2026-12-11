public import Foundation
import Macros
import Markup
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

public enum SupportReportDocument {
    public static func render(_ snapshot: SupportReportSnapshot) -> String {
        let generated = snapshot.generatedAt.formatted(date: .long, time: .standard)
        return MarkupNode.element("html", ["lang": "en"], [
            .element("head", [:], [
                .element("meta", ["charset": "utf-8"]),
                .element("meta", ["name": "viewport", "content": "device-width, initial-scale=1"]),
                .element("title", [:], [.text("Transform Diagnostics Report")]),
                .element("style", [:], [.raw(css)]),
            ]),
            .element("body", [:], [
                .element("h1", [:], [.text("Transform Diagnostics Report")]),
                .element("p", ["class": "meta"], [.text("Generated \(generated)")]),
            ] + snapshot.chapters.map(section)),
        ]).html
    }

    private static func section(_ chapter: SupportReportSnapshot.Chapter) -> MarkupNode {
        .element("section", [:], [
            .element("h2", [:], [.text(chapter.title)]),
            .element("dl", [:], chapter.rows.flatMap { row in
                [
                    .element("dt", [:], [.text(row.key)]),
                    .element("dd", [:], [.element("pre", [:], [.text(row.value)])]),
                ]
            }),
        ])
    }

    private static let css = """
    :root {
      --ink: light-dark(#000000, #ffffff);
      --muted: #808080;
      --background: light-dark(#ffffff, #000000);
    }
    html {
      color-scheme: light dark;
    }
    body {
      margin: 0 auto;
      max-width: 42rem;
      padding: 4rem 1.5rem;
      background: var(--background);
      color: var(--ink);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Noto Sans", "Noto Sans SC", sans-serif;
      font-size: 1rem;
      line-height: 1.625;
      -webkit-font-smoothing: antialiased;
      -moz-osx-font-smoothing: grayscale;
    }
    h1 {
      font-size: 1.5rem;
      font-weight: 600;
      letter-spacing: -0.01em;
      margin: 0 0 3rem;
    }
    h2 {
      font-size: 0.75rem;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--muted);
      margin: 0 0 1rem;
    }
    section {
      margin: 0 0 3rem;
    }
    dl {
      display: grid;
      grid-template-columns: 11rem 1fr;
      gap: 0.5rem 1rem;
      margin: 0;
      font-size: 0.875rem;
    }
    dt {
      color: var(--muted);
    }
    dd {
      margin: 0;
    }
    pre {
      margin: 0;
      white-space: pre-wrap;
      word-break: break-word;
      font: inherit;
    }
    .meta {
      color: var(--muted);
      margin: -2rem 0 3rem;
    }
    """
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

    private static func chapter(
        _ title: String,
        _ rows: [(String, String)],
    ) -> SupportReportSnapshot.Chapter {
        SupportReportSnapshot.Chapter(
            title: title,
            rows: rows.map { SupportReportSnapshot.Row(key: $0.0, value: $0.1) },
        )
    }

    private static func appChapter() -> SupportReportSnapshot.Chapter {
        let process = ProcessIdentity.current
        return chapter("App", [
            ("Name", process.name),
            ("Bundle ID", process.bundleID),
            ("Version", process.version),
            ("Build", process.buildVersion),
            ("OS", process.osVersion),
        ])
    }

    private static func systemChapter() -> SupportReportSnapshot.Chapter {
        let process = ProcessInfo.processInfo
        return chapter("System", [
            ("Model", deviceModel()),
            ("Locale", Locale.current.identifier),
            ("Time zone", TimeZone.current.identifier),
            ("Memory", formattedBytes(Int64(clamping: process.physicalMemory))),
            (
                "Uptime",
                Duration.seconds(process.systemUptime).formatted(
                    .units(allowed: [.days, .hours, .minutes], width: .abbreviated),
                ),
            ),
        ])
    }

    private static func preferencesChapter() -> SupportReportSnapshot.Chapter {
        let preferences = DiagnosticsPreferences.shared
        return chapter("Diagnostics Preferences", [
            ("Collect crash reports", String(preferences.collectCrashReports)),
            ("Include logs in export", String(preferences.includeLogsInExport)),
            ("Log export window", "\(preferences.logExportWindowHours) hours"),
        ])
    }

    private static func reportsChapter() -> SupportReportSnapshot.Chapter {
        let rows = ReportCatalog.all().map { report in
            (
                report.id,
                [
                    report.kind.label,
                    report.document.summary,
                    formattedBytes(Int64(clamping: report.byteCount)),
                ].joined(separator: ", "),
            )
        }
        return chapter(
            "Reports",
            rows.isEmpty ? [("Status", "No reports on this device.")] : rows,
        )
    }

    private static func statisticsChapter() -> SupportReportSnapshot.Chapter {
        let statistics = Log.shared.statistics()
        var rows: [(String, String)] = [
            ("Events emitted", String(statistics.events.emitted)),
            ("Errors", String(statistics.events.errors)),
        ]
        rows += statistics.events.byLevel
            .sorted { $0.key < $1.key }
            .map { ("Level \($0.key)", String($0.value)) }
        rows += statistics.meters.counters
            .map { ("Counter \($0.name)", String($0.value)) }
        rows += statistics.meters.timers
            .map { ("Timer \($0.name)", "\($0.count) samples, \($0.totalSeconds) s total") }
        return chapter("Statistics", rows)
    }

    private static func logsChapter() async throws -> SupportReportSnapshot.Chapter? {
        let temporary = Temporary.directory()
            .file("SupportReport-\(UUID().uuidString).json")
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
        var lines = String(decodingUTF8: data)
            .split(separator: "\n", omittingEmptySubsequences: true)
        if truncated, !lines.isEmpty {
            lines.removeFirst()
        }

        return chapter("Recent Logs", [("Log entries", lines.joined(separator: "\n"))])
    }

    private static func formattedBytes(_ count: Int64) -> String {
        Formatting.byteCount(UInt64(max(0, count)))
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
            .folder("settings.support")
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.file(reportFileName)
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
