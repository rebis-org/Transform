public import Foundation
import Macros

@MemberwiseInit
public struct PresenceMarker: Sendable {
    public let url: URL

    public var isRaised: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func raise() {
        try? DiagnosticsContainer.ensure(url.deletingLastPathComponent())
        try? Data().write(to: url, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

extension PresenceMarker {
    public static func cleanExit(in directory: URL) -> Self {
        Self(url: directory.appending(path: "clean", directoryHint: .notDirectory))
    }

    static func collectionSwitch(in root: URL) -> Self {
        Self(url: root.appending(path: "collection-enabled", directoryHint: .notDirectory))
    }
}
