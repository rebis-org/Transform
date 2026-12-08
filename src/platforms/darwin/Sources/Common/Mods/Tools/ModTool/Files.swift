import Foundation
import Substrate

enum Files {
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.fileSystemPath)
    }

    static func values(of url: URL, keys: Set<URLResourceKey>) throws(ModToolError) -> URLResourceValues {
        do {
            return try url.resourceValues(forKeys: keys)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be read: \(error.localizedDescription)")
        }
    }

    static func read(_ url: URL) throws(ModToolError) -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be read: \(error.localizedDescription)")
        }
    }

    static func write(_ data: consuming Data, to url: URL) throws(ModToolError) {
        try create(url.deletingLastPathComponent())
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be written: \(error.localizedDescription)")
        }
    }

    static func create(_ url: URL) throws(ModToolError) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be created: \(error.localizedDescription)")
        }
    }

    static func move(_ url: URL, to destination: URL) throws(ModToolError) {
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be moved: \(error.localizedDescription)")
        }
    }

    static func copy(_ url: URL, to destination: URL) throws(ModToolError) {
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be copied: \(error.localizedDescription)")
        }
    }

    static func replace(_ url: URL, with replacement: URL) throws(ModToolError) -> URL {
        let result: URL?
        do {
            result = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be replaced: \(error.localizedDescription)")
        }
        guard let result else {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be replaced.")
        }

        return result
    }

    static func remove(_ url: URL) throws(ModToolError) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be removed: \(error.localizedDescription)")
        }
    }

    static func children(of url: URL) throws(ModToolError) -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be read: \(error.localizedDescription)")
        }
    }
}
