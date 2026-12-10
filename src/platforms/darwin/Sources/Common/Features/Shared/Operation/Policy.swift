public import Backend
public import Foundation

public enum WriteScope {
    public static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    public static func directory(for destination: URL) -> URL {
        if isDirectory(destination) { destination } else { destination.deletingLastPathComponent() }
    }

    public static func isWritable(_ directory: URL) -> Bool {
        Bookmarks.shared.access(url: directory) {
            canCreateFile(in: directory)
        }
    }

    private static func canCreateFile(in directory: URL) -> Bool {
        let probe = directory.appending(
            path: ".transform-write-probe-\(UUID().uuidString)",
            directoryHint: .notDirectory,
        )
        guard FileManager.default.createFile(atPath: probe.path, contents: nil) else { return false }

        try? FileManager.default.removeItem(at: probe)
        return true
    }
}

public enum ExtractionLayout {
    public static func destination(
        _ base: URL,
        archive: URL,
        entries: [StdKitListedEntry],
        exclusions: [Exclusions.Rule],
    ) -> URL {
        guard carriesContainer(entries: entries, exclusions: exclusions) else { return base }

        return base.appending(
            path: archive.deletingPathExtension().lastPathComponent,
            directoryHint: .isDirectory,
        )
    }

    private static func carriesContainer(
        entries: [StdKitListedEntry],
        exclusions: [Exclusions.Rule],
    ) -> Bool {
        let evaluator = Exclusions.evaluator(for: exclusions)
        var root: String?
        var hasDescendant = false
        for entry in entries where !evaluator.isExcluded(path: entry.name) {
            guard let components = try? StdKitExtractor.targetComponents(
                rawPath: entry.name,
                stripComponents: 0,
                allowBackslashes: true,
            ), let head = components.first else { continue }

            if let root, root != head { return true }

            root = root ?? head
            hasDescendant = hasDescendant || components.count > 1
        }

        return !hasDescendant
    }
}
