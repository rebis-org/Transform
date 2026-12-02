public import Foundation
import Dx
import Substrate
import SwiftProtobuf

public enum LogPersistence {
    public static var directory: URL {
        LogSink.directory
    }

    public static var windowHours: Int {
        DiagnosticsPreferences.shared.logExportWindowHours
    }

    public static var maximumExportBytes: UInt64 {
        DiagnosticsPreferences.shared.logExportMaxSizeBytes
    }

    static var policy: LogFiles.Policy {
        let preferences = DiagnosticsPreferences.shared
        return LogFiles.Policy(
            retentionHours: preferences.logExportWindowHours,
            maximumBytes: preferences.logExportMaxSizeBytes,
        )
    }

    public static func install() {
        LogSink.install(policy: policy)
    }

    public static var exportSource: LogSource {
        .persistedThenSystem(directory: directory)
    }

    public static func export(to url: URL) async throws {
        try await LogExport.export(
            since: Date(timeIntervalSinceNow: -TimeInterval(windowHours) * 3_600),
            to: url,
            maximumBytes: maximumExportBytes,
            source: exportSource,
        )
    }
}

public enum LogExport {
    public static var exportedSubsystem: String {
        Log.shared.subsystem
    }

    public static let maximumExportedEntries = 10_000

    public static func export(
        since startDate: Date,
        to url: URL,
        maximumBytes: UInt64? = nil,
        source: LogSource = .osLogStore(),
    ) async throws {
        let entries = try await source.entries(matching: Query(
            identity: Identity(subsystem: exportedSubsystem, category: ""),
            startEpochSeconds: startDate.timeIntervalSince1970,
            maximumEntries: maximumExportedEntries,
        ))

        let records = entries.lazy
            .filter { $0.identity.subsystem == exportedSubsystem }
            .map { LogRecord($0) }
        let written = try write(records, to: url, mode: .export(maximumBytes: maximumBytes))
        Logs.emit(
            "diagnostics.logs.exported",
            category: .diagnostics,
            fields: [
                "matched": .integer(Int64(entries.count)),
                "written": .integer(Int64(written.count)),
                "bytes": .integer(Int64(clamping: written.bytes)),
            ],
        )
    }

    public static func exportSession(to url: URL) throws {
        _ = try write(
            Log.shared.records().map { LogRecord($0) },
            to: url,
            mode: .session,
        )
    }

    private enum Mode {
        case export(maximumBytes: UInt64?)
        case session

        var maximumBytes: UInt64? {
            switch self {
            case let .export(maximumBytes):
                maximumBytes

            case .session:
                nil
            }
        }

        var deduplicates: Bool {
            switch self {
            case .export:
                true

            case .session:
                false
            }
        }

        var checksCancellation: Bool {
            deduplicates
        }
    }

    private static func write(
        _ records: some Sequence<LogRecord>,
        to url: URL,
        mode: Mode,
    ) throws -> (count: Int, bytes: Int) {
        let sink = try JSONLineSink(url: url)
        var count = 0
        var bytes = 0
        var seen = Set<Data>()

        for record in records {
            if mode.checksCancellation {
                try Task.checkCancellation()
            }
            if mode.deduplicates {
                guard let fingerprint = try? record.serializedData(),
                      seen.insert(fingerprint).inserted
                else { continue }
            }

            bytes += try sink.write(record)
            count += 1
            if let maximumBytes = mode.maximumBytes, UInt64(bytes) >= maximumBytes { break }
        }
        try sink.close()
        return (count, bytes)
    }
}
