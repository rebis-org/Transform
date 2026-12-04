public import Foundation
import Substrate
import SwiftProtobuf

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
        let written = try write(
            records,
            to: url,
            maximumBytes: maximumBytes,
            distinct: true,
            cancellable: true,
        )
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
            maximumBytes: nil,
            distinct: false,
            cancellable: false,
        )
    }

    private static func write(
        _ records: some Sequence<LogRecord>,
        to url: URL,
        maximumBytes: UInt64?,
        distinct: Bool,
        cancellable: Bool,
    ) throws -> (count: Int, bytes: Int) {
        let sink = try JSONLineSink(url: url)
        var count = 0
        var bytes = 0
        var seen = Set<Data>()

        for record in records {
            if cancellable {
                try Task.checkCancellation()
            }
            if distinct {
                guard let fingerprint = try? record.serializedData(),
                      seen.insert(fingerprint).inserted
                else { continue }
            }

            bytes += try sink.write(record)
            count += 1
            if let maximumBytes, UInt64(bytes) >= maximumBytes { break }
        }
        try sink.close()
        return (count, bytes)
    }
}
