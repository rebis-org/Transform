public import Foundation
import Darwin

public enum ModsHelperExit {
    public static let processBudget: Int32 = 75
}

public enum ModsRoot {
    public static let relativePath = "Transform/Mods"

    public static func url(in applicationSupport: URL) -> URL {
        applicationSupport.appending(path: relativePath, directoryHint: .isDirectory)
    }

    public static var applicationSupport: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.temporaryDirectory
    }

    public static var defaultRoot: URL {
        url(in: applicationSupport)
    }

    public static func helper(in bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL.appending(path: "Contents/Helpers/ModsHelper", directoryHint: .notDirectory)
        return FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) ? url : nil
    }
}

public enum ModsHostVersion {
    public static let host: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        ?? fromExecutable(Bundle.main.bundlePath)
        ?? "0"

    public static func fromExecutable(_ path: String, fileManager: FileManager = .default) -> String? {
        var directory = URL(filePath: path).deletingLastPathComponent()
        for _ in 0 ..< 4 {
            for candidate in ["Contents/Info.plist", "Info.plist"] {
                let info = directory.appending(path: candidate)
                guard fileManager.fileExists(atPath: info.path(percentEncoded: false)),
                      let data = try? Data(contentsOf: info),
                      let plist = try? unsafe PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let version = plist["CFBundleShortVersionString"] as? String else { continue }

                return version
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }
}

public enum ModsServiceIdentity {
    public static let suffix = ".mods.service"
    public static let fallbackBundleIdentifier = "dev.rebis.transform"

    public static func name(for bundleIdentifier: String) -> String {
        bundleIdentifier + suffix
    }

    public static func serviceIdentifier(in bundle: Bundle = .main) -> String {
        let identifier = bundle.bundleIdentifier ?? fallbackBundleIdentifier
        return identifier.hasSuffix(suffix) ? identifier : name(for: identifier)
    }

    public static func applicationIdentifier(in bundle: Bundle = .main) -> String {
        String(serviceIdentifier(in: bundle).dropLast(suffix.count))
    }
}

public enum ModsSignals {
    public static func ignorePeerClosure() {
        signal(SIGPIPE, SIG_IGN)
    }
}
