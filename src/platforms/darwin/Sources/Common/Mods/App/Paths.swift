public import Foundation
import ModsABI

public enum ModsPaths {
    public static var defaultRoot: URL { ModsRoot.defaultRoot }

    public static func bundledHelper(in bundle: Bundle = .main) -> URL? {
        ModsRoot.helper(in: bundle)
    }

    public static func bookmark(for root: URL) -> Data? {
        try? root.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
