import Foundation

public enum AppGroup {
    public static let bundleIdentifier = "dev.rebis.transform"
    public static let identifier = "group." + bundleIdentifier
}

enum ProcessFacts {
    static let name: String =
        Bundle.main.infoDictionary?["CFBundleName"] as? String
            ?? ProcessInfo.processInfo.processName
    static let marketingVersion: String =
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    static let buildVersion: String =
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
}
