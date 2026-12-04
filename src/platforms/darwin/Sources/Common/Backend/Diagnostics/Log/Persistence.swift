public import Foundation
import Dx
import Substrate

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
