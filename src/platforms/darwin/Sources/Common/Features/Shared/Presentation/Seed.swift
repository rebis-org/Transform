public import Backend
public import Foundation

public enum UITestSeed {
    public static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-TransformUITestState")
    }

    package static func state() -> UITestState? {
        guard isActive else { return nil }
        guard let raw = value(after: "-TransformUITestState"), let state = UITestState(rawValue: raw) else {
            assertionFailure("Unknown -TransformUITestState value")
            return nil
        }

        return state
    }

    public static func settingArgument(_ name: String) -> String? {
        guard isActive else { return nil }

        return value(after: "-TransformUITest\(name)")
    }

    private static func value(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), arguments.index(after: index) < arguments.endIndex
        else { return nil }

        return arguments[arguments.index(after: index)]
    }

    @MainActor
    public static func configureSettings(_ model: AppSettingsModel) {
        guard isActive else { return }

        if let scope = settingArgument("Scope") {
            model.showsAllSettings = scope == "full"
        }
        switch settingArgument("Presets") {
        case "empty":
            model.presetsArchive([])
            model.presetsExtract([])

        case "full":
            model.presetsArchive([
                ArchivePreset(name: "Audit Archive", format: .zip, isDefault: true),
            ])
            model.presetsExtract([
                ExtractPreset(name: "Audit Extract", isDefault: true),
            ])

        default:
            break
        }
    }

    @MainActor
    public static func seedCapabilities(_ load: @MainActor (Capabilities) -> Void) {
        load(CapabilityProbe.matrix)
    }

    @MainActor
    public static func seedSnapshots(_ track: @MainActor (TaskProgressSnapshot) -> Void) {
        for snapshot in TaskCenterPreviewRows.snapshots() {
            track(snapshot)
        }
    }

    public static func singleFileFormat(browsable: Bool, decompressable: Bool) -> Format? {
        let matrix = CapabilityProbe.matrix
        return Format.allCases.first { format in
            guard matrix[format] != nil else { return false }

            return matrix.supports(.browseArchive, format) == browsable
                && matrix.supports(.decompress, format) == decompressable
        }
    }

    public static func seedFile(named name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: name, directoryHint: .notDirectory)
        try? Data().write(to: url, options: .atomic)
        return url
    }

    public static func seedDirectory(named name: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

package enum UITestState: String, CaseIterable, Sendable {
    case browser = "browser"

    case workbench = "workbench"

    case create = "create"

    case unarchive = "unarchive"

    case decompress = "decompress"

    case tasks = "tasks"

    case settings = "settings"
}
