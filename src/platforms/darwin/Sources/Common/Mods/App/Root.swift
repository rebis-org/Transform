public import Foundation
import Observation

@MainActor
@Observable
public final class ModsRootScope {
    public private(set) var root: URL = ModsPaths.defaultRoot
    public private(set) var usesDefaultRoot = true
    private var access: ScopedAccess?

    public func resolve(_ bookmark: Data?) {
        access = nil
        if let bookmark, let url = Self.open(bookmark) {
            access = ScopedAccess(url)
            root = url
            usesDefaultRoot = false
        } else {
            root = ModsPaths.defaultRoot
            usesDefaultRoot = true
        }
    }

    private static func open(_ data: Data) -> URL? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &stale,
        ) else { return nil }

        return url
    }
}

private final class ScopedAccess {
    private let url: URL

    init(_ url: URL) {
        self.url = url
        _ = url.startAccessingSecurityScopedResource()
    }

    deinit {
        url.stopAccessingSecurityScopedResource()
    }
}
