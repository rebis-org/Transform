public import Foundation
public import Substrate
import Macros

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

@MemberwiseInit
public struct DiagnosticsProcessIdentity: Sendable {
    public let bundleID: String
    public let name: String
    public let version: String
    public let buildVersion: String

    public static var current: Self {
        let bundle = Bundle.main
        let info = bundle.infoDictionary
        return Self(
            bundleID: bundle.bundleIdentifier ?? AppGroup.bundleIdentifier,
            name: ProcessInfo.processInfo.processName,
            version: info?["CFBundleShortVersionString"] as? String ?? "",
            buildVersion: info?["CFBundleVersion"] as? String ?? "",
        )
    }
}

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

@MemberwiseInit
public struct DiagnosticsCollection: Sendable {
    private let marker: PresenceMarker

    public var isEnabled: Bool {
        marker.isRaised
    }

    public func setEnabled(_ isEnabled: Bool) {
        if isEnabled {
            marker.raise()
        } else {
            marker.clear()
        }
    }
}

extension DiagnosticsCollection {
    public static let shared = Self(marker: .collectionSwitch(in: DiagnosticsContainer.root))
}

public enum LogSink {
    public static var directory: URL {
        DiagnosticsContainer.directory("logs")
    }

    public static func install(policy: LogFiles.Policy = LogFiles.Policy()) {
        LogFiles.attach(directory: directory, policy: policy)
    }
}

public enum ProcessDiagnostics {
    public static func startLogSink(policy: LogFiles.Policy = LogFiles.Policy()) {
        LogSink.install(policy: policy)
    }
}
