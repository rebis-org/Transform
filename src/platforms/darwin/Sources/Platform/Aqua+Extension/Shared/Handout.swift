import Backend
import Foundation

struct Handouts: Sendable {
    let directory: URL
    let prefix: String
    let directoriesOnly: Bool
    let retention: @Sendable () -> TimeInterval

    func makeURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        return directory.appending(
            path: "\(prefix)\(UUID().uuidString)",
            directoryHint: directoriesOnly ? .isDirectory : .notDirectory,
        )
    }

    func stage(_ data: consuming Data) throws -> URL {
        let url = try makeURL()
        try data.write(to: url, options: .atomic)
        return url
    }

    func sweep(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-retention())
        StaleFiles.remove(
            in: directory,
            matchingPrefix: prefix,
            olderThan: cutoff,
            directoriesOnly: directoriesOnly,
        )
    }
}
