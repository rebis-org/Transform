import Foundation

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

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
