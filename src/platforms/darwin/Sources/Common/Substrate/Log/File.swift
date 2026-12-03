public import Foundation
import SwiftProtobuf

public enum LogFiles {
    public static let fileExtension = RecordFrame.streamFileExtension

    public struct Policy: Sendable {
        public var retentionHours: Int
        public var maximumBytes: UInt64

        public init(retentionHours: Int = 24, maximumBytes: UInt64 = 50 << 20) {
            self.retentionHours = max(1, retentionHours)
            self.maximumBytes = maximumBytes
        }
    }

    private struct Writer: Sendable {
        let handle: FileHandle
        var bytes: UInt64
    }

    private static let writer = Locked<Writer?>(nil)

    public static func attach(
        directory: URL,
        policy: Policy = Policy(),
        processName: String = ProcessInfo.processInfo.processName,
    ) {
        writer.withLock { current in
            guard current == nil else { return }

            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                prune(directory: directory, policy: policy)

                let url = directory.appending(
                    path: fileName(processName: processName),
                    directoryHint: .notDirectory,
                )
                guard FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600],
                ) else { return }

                current = try Writer(handle: FileHandle(forWritingTo: url), bytes: 0)
            } catch {
                current = nil
            }
        }
    }

    public static func detach() {
        writer.withLock { current in
            try? current?.handle.close()
            current = nil
        }
    }

    static func append(_ record: borrowing Record) {
        writer.withLock { current in
            guard var state = current,
                  let body = try? LogRecord(record).serializedData(),
                  let data = try? RecordFrame.wrap(body)
            else { return }

            do {
                try state.handle.write(contentsOf: data)
                state.bytes += UInt64(data.count)
                current = state
            } catch {
                try? state.handle.close()
                current = nil
            }
        }
    }

    private struct Survivor {
        let url: URL
        let modified: Date
        let bytes: UInt64
    }

    private static func prune(directory: URL, policy: Policy) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(policy.retentionHours) * 3_600)
        var survivors: [Survivor] = []

        for file in files where file.pathExtension == fileExtension {
            let values = try? file.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast
            let bytes = UInt64(values?.fileSize ?? 0)
            if modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            } else {
                survivors.append(Survivor(url: file, modified: modified, bytes: bytes))
            }
        }

        var total = survivors.reduce(UInt64(0)) { $0 + $1.bytes }
        for entry in survivors.sorted(by: { $0.modified < $1.modified }) {
            guard total > policy.maximumBytes else { break }

            try? FileManager.default.removeItem(at: entry.url)
            total -= min(total, entry.bytes)
        }
    }

    private static func fileName(processName: String) -> String {
        let safeName = processName.replacing("/", with: "_")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = formatter.string(from: Date())
        return "\(safeName)-\(stamp)-\(ProcessInfo.processInfo.processIdentifier).\(fileExtension)"
    }
}
