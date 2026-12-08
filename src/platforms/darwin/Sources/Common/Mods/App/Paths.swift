public import Foundation
import ModsABI
import Substrate

public enum ModsPaths {
    public static var defaultRoot: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            .map { ModsRoot.url(in: $0) }
            ?? FileManager.default.temporaryDirectory.appending(path: ModsRoot.relativePath, directoryHint: .isDirectory)
    }

    public static func bundledHelper(in bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL.appending(path: "Contents/Helpers/ModsHelper", directoryHint: .notDirectory)
        return FileManager.default.isExecutableFile(atPath: url.fileSystemPath) ? url : nil
    }

    public static func bookmark(for root: URL) -> Data? {
        try? root.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
