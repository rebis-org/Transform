import Foundation
import Macros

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
            bundleID: bundle.bundleIdentifier ?? "dev.rebis.transform",
            name: ProcessInfo.processInfo.processName,
            version: info?["CFBundleShortVersionString"] as? String ?? "",
            buildVersion: info?["CFBundleVersion"] as? String ?? "",
        )
    }
}
