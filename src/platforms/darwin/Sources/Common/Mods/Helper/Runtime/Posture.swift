public import Foundation
import Security

public enum ModsPosture {
    public enum Refusal: String, Sendable {
        case notSandboxed = "The process does not run under the application sandbox."
    }

    public static func refusal(environment: [String: String] = ProcessInfo.processInfo.environment) -> Refusal? {
        #if DEBUG
            if environment["MODS_POSTURE_SELFTEST"] == "1" { return nil }
        #endif
        guard isSandboxed else { return .notSandboxed }

        return nil
    }

    private static let isSandboxed: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }

        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        return (value as? Bool) == true
    }()
}
