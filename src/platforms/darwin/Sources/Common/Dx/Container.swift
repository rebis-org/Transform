public import Foundation
import Substrate

public enum DiagnosticsContainer {
    private static let directoryName = "Diagnostics"

    public static let root: URL = {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppGroup.identifier,
        ) {
            return container.appending(path: directoryName, directoryHint: .isDirectory)
        }

        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appending(path: "Transform", directoryHint: .isDirectory)
            ?? FileManager.default.temporaryDirectory

        return base.appending(path: directoryName, directoryHint: .isDirectory)
    }()

    public static func directory(_ component: String) -> URL {
        root.appending(path: component, directoryHint: .isDirectory)
    }

    public static func ensure(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
