public import Foundation
import Substrate

public enum ModsSamples {
    public static let identifiers = samples.map(\.id)

    private struct Sample: Sendable {
        let id: String
        let entry: String

        var files: [String] { ["mod.json", entry] }
    }

    private static let samples = [
        Sample(id: "dev.rebis.sample.js", entry: "main.js"),
        Sample(id: "dev.rebis.sample.wasm", entry: "main.wasm"),
    ]

    public static func hasInstalled(in root: URL = ModsPaths.defaultRoot, source: URL? = nil) -> Bool {
        !installedIdentifiers(in: root, source: source).isEmpty
    }

    public static func installedIdentifiers(in root: URL = ModsPaths.defaultRoot, source: URL? = nil) -> [String] {
        guard let source = source ?? bundledSource() else { return [] }

        return samples.filter { matches($0, root: root, source: source) }.map(\.id)
    }

    @discardableResult
    public static func install(into root: URL = ModsPaths.defaultRoot, source: URL? = nil) throws -> [URL] {
        let fileManager = FileManager.default
        guard let source = source ?? bundledSource(),
              fileManager.fileExists(atPath: source.fileSystemPath) else { return [] }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var installed: [URL] = []
        for sample in samples {
            let from = source.appending(path: sample.id, directoryHint: .isDirectory)
            let to = root.appending(path: sample.id, directoryHint: .isDirectory)
            guard isComplete(sample, in: from),
                  !fileManager.fileExists(atPath: to.fileSystemPath) else { continue }

            try fileManager.copyItem(at: from, to: to)
            installed.append(to)
        }
        return installed
    }

    @discardableResult
    public static func uninstall(from root: URL = ModsPaths.defaultRoot, source: URL? = nil) throws -> [URL] {
        guard let source = source ?? bundledSource() else { return [] }

        let fileManager = FileManager.default
        var removed: [URL] = []
        for sample in samples where matches(sample, root: root, source: source) {
            let installed = root.appending(path: sample.id, directoryHint: .isDirectory)
            try fileManager.removeItem(at: installed)
            removed.append(installed)
        }
        return removed
    }

    private static func matches(_ sample: Sample, root: URL, source: URL) -> Bool {
        let shipped = source.appending(path: sample.id, directoryHint: .isDirectory)
        let installed = root.appending(path: sample.id, directoryHint: .isDirectory)
        for name in sample.files {
            let shippedFile = shipped.appending(path: name)
            let installedFile = installed.appending(path: name)

            guard let shippedValues = try? shippedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  let installedValues = try? installedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  shippedValues.isRegularFile == true,
                  installedValues.isRegularFile == true,
                  shippedValues.fileSize == installedValues.fileSize,
                  let shippedData = try? Data(contentsOf: shippedFile),
                  let installedData = try? Data(contentsOf: installedFile),
                  shippedData == installedData else {
                return false
            }
        }
        return true
    }

    private static func isComplete(_ sample: Sample, in directory: URL) -> Bool {
        sample.files.allSatisfy {
            FileManager.default.fileExists(atPath: directory.appending(path: $0).fileSystemPath)
        }
    }

    private static func bundledSource() -> URL? {
        Bundle.main.resourceURL?.appending(path: "Mods", directoryHint: .isDirectory)
    }
}
