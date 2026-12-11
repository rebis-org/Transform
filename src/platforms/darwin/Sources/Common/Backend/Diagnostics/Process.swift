public import Dx
public import Substrate
import Foundation

public enum ProcessRole: Int, Sendable {
    case application = 1
    case appExtension = 2

    var isApplication: Bool {
        self == .application
    }

    var label: String {
        if isApplication { "application" } else { "extension" }
    }

    var memoryRole: MemoryRole {
        MemoryRole(rawValue: rawValue) ?? .unspecified
    }
}

extension ProcessIdentity {
    public init(
        bundleID: String,
        name: String,
        version: String,
        buildVersion: String,
        osVersion: String? = nil,
        pid: Int32? = nil,
    ) {
        self.init()
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.buildVersion = buildVersion
        if let osVersion { self.osVersion = osVersion }
        if let pid { self.pid = pid }
    }

    public static var current: Self {
        let identity = DiagnosticsProcessIdentity.current
        let process = ProcessInfo.processInfo
        return Self(
            bundleID: identity.bundleID,
            name: identity.name,
            version: identity.version,
            buildVersion: identity.buildVersion,
            osVersion: process.operatingSystemVersionString,
            pid: process.processIdentifier,
        )
    }

    var directoryComponent: String {
        bundleID.replacing("/", with: "_")
    }
}

extension ProcessDiagnostics {
    public static func startForExtension() {
        LogPersistence.install()

        guard DiagnosticsCollection.shared.isEnabled else { return }

        NativeCrashCapture.install(role: .appExtension)
        MemoryRecorder.shared.install(
            MemoryRecorder.Configuration(role: .appExtension, isEnabled: true),
        )
    }

    public static func markCleanExit() {
        MemoryRecorder.shared.markCleanExit()
    }
}
