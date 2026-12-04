public import Foundation
internal import kernel
import Darwin
import Macros
import Substrate

public enum FileTimestamp {
    private static let separatedTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )
    private static let compactTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )
    private static let uniqueTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits).\(secondFraction: .fractional(6))",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )

    public static func make(_ date: Date = .now, compactTime compact: Bool = false) -> String {
        date.formatted(compact ? compactTime : separatedTime)
    }

    public static func makeUnique(_ date: Date = .now) -> String {
        date.formatted(uniqueTime)
    }
}

public enum Emission {
    static let stagingPrefix = ".transform-emission-"

    public static let residueTolerance: TimeInterval = 24 * 60 * 60

    public static func sweep(near destination: URL, now: Date = .now) -> Int {
        let removed = StaleFiles.remove(
            in: destination.deletingLastPathComponent(),
            matchingPrefix: stagingPrefix,
            olderThan: now.addingTimeInterval(-residueTolerance),
            includingHidden: true,
        )
        if removed > 0 {
            Logs.emit(
                "engine.emission.residueReclaimed",
                category: .engine,
                level: .debug,
                fields: ["count": .integer(Int64(removed))],
            )
        }
        return removed
    }

    public static func write(_ data: Data, to destination: URL) throws {
        let staging = try stage(data, near: destination)
        do {
            try commit(staging, to: destination)
        } catch {
            try? discard(staging)
            throw error
        }
    }

    public static func stage(_ data: Data, near destination: URL) throws -> URL {
        let staging = try stage(near: destination)
        do {
            let handle = try FileHandle(forWritingTo: staging)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        } catch {
            try? discard(staging)
            throw error
        }
        return staging
    }

    public static func stage(near destination: URL) throws -> URL {
        let staging = stagingURL(near: destination)
        try Data().write(to: staging)
        return staging
    }

    public static func stagingURL(near destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appending(path: "\(stagingPrefix)\(UUID().uuidString).tmp", directoryHint: .notDirectory)
    }

    @discardableResult
    public static func recover(at target: URL) throws -> Bool {
        var recovered = false
        let status = target.fileSystemPath.withCString { targetPath in
            unsafe kernel_fs_recover(targetPath, &recovered)
        }
        guard status == KERNEL_STATUS_OK else {
            throw KernelClient.kernelError(status, context: "recover the staged file")
        }

        return recovered
    }

    public static func commit(_ staging: URL, to destination: URL) throws {
        var rollbackFailed = false
        let status = staging.fileSystemPath.withCString { stagingPath in
            destination.fileSystemPath.withCString { destinationPath in
                unsafe kernel_fs_commit(stagingPath, destinationPath, &rollbackFailed)
            }
        }
        guard status == KERNEL_STATUS_OK else {
            if rollbackFailed {
                throw StdKitError.rollbackFailure()
            }
            throw KernelClient.kernelError(status, context: "commit the staged file")
        }
    }

    public static func publish(_ staging: URL, over target: URL) throws {
        let status = staging.fileSystemPath.withCString { stagingPath in
            target.fileSystemPath.withCString { targetPath in
                unsafe Darwin.rename(stagingPath, targetPath)
            }
        }
        let failureCode = status == 0 ? 0 : errno
        guard failureCode == 0 else {
            throw FileSystemError(
                "publish",
                target.fileSystemPath,
                cause: "rename failed with errno \(failureCode)",
            )
        }
    }

    public static func discard(_ staging: URL) throws {
        let status = staging.fileSystemPath.withCString { unsafe kernel_fs_discard($0) }
        guard status == KERNEL_STATUS_OK else {
            throw KernelClient.kernelError(status, context: "discard the staged file")
        }
    }
}

public enum Quarantine {
    private static let attributeName = "com.apple.quarantine"

    @MemberwiseInit
    public struct Mark: Sendable {
        public let properties: [String: any Sendable]
        public let raw: Data

        init(decoding decoded: [String: Any], raw: Data) {
            self.init(properties: decoded.compactMapValues(Self.sendable), raw: raw)
        }

        private static func sendable(_ value: Any) -> (any Sendable)? {
            switch value {
            case let value as String:
                value

            case let value as Date:
                value

            case let value as UUID:
                value

            case let value as URL:
                value

            case let value as NSNumber:
                value

            default:
                nil
            }
        }
    }

    public static func mark(at url: URL) -> Mark? {
        #if canImport(Darwin)
            let size = unsafe getxattr(url.fileSystemPath, attributeName, nil, 0, 0, 0)
            guard size > 0 else { return nil }

            var buffer = [UInt8](repeating: 0, count: size)
            let read = unsafe getxattr(url.fileSystemPath, attributeName, &buffer, size, 0, 0)
            guard read == size else { return nil }

            return Mark(
                decoding: Self.decodedProperties(of: url),
                raw: Data(buffer),
            )
        #else
            return nil
        #endif
    }

    private static func decodedProperties(of url: URL) -> [String: Any] {
        #if os(macOS)
            (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
        #else
            [:]
        #endif
    }

    public static func apply(_ mark: Mark, at url: URL) {
        #if canImport(Darwin)
            #if os(macOS)
                if !mark.properties.isEmpty {
                    var values = URLResourceValues()
                    values.quarantineProperties = Dictionary(uniqueKeysWithValues: mark.properties.map { ($0.key, $0.value as Any) })
                    var target = url
                    if (try? target.setResourceValues(values)) != nil { return }
                }
            #endif
            setRawAttribute(mark.raw, at: url)
        #endif
    }

    public static func applyToLink(_ mark: Mark, at url: URL) {
        #if canImport(Darwin)
            setRawAttribute(mark.raw, at: url, options: XATTR_NOFOLLOW)
        #endif
    }

    #if canImport(Darwin)
        private static func setRawAttribute(_ data: Data, at url: URL, options: Int32 = 0) {
            guard !data.isEmpty else { return }

            let status = unsafe data.withUnsafeBytes { buffer in
                unsafe setxattr(url.fileSystemPath, attributeName, buffer.baseAddress, buffer.count, 0, options)
            }
            guard status != 0 else { return }

            let failureCode = errno
            Logs.emit(
                "sandbox.quarantine.inheritFailed",
                category: .sandbox,
                level: .warning,
                message: "Cannot inherit quarantine for \(mask(url.fileSystemPath)): errno \(failureCode)",
                fields: ["target": .text(mask(url.fileSystemPath)), "errno": .integer(Int64(failureCode))],
            )
        }
    #endif
}

public enum Temporary: Sendable {
    public enum Directory: String, CaseIterable, Equatable, Sendable {
        case systemDefault = "systemDefault"
        case applicationSupport = "applicationSupport"
    }

    static let productComponent = "Transform"

    private static let policy = Locked(Directory.systemDefault)

    public static func setDefaultPolicy(_ policy: Directory) {
        Self.policy.withLock { $0 = policy }
    }

    public static func directory(for policy: Directory? = nil) -> URL {
        let effective: Directory = policy ?? Self.policy.withLock { $0 }

        return switch effective {
        case .systemDefault:
            FileManager.default.temporaryDirectory

        case .applicationSupport:
            applicationSupportDirectory()
        }
    }

    private static func applicationSupportDirectory() -> URL {
        guard let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appending(path: productComponent, directoryHint: .isDirectory)
            .appending(path: "Temp", directoryHint: .isDirectory)
        else {
            return FileManager.default.temporaryDirectory
        }

        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}

public enum StaleFiles {
    @discardableResult
    public static func remove(
        in directory: URL,
        matchingPrefix prefix: String,
        olderThan cutoff: Date,
        directoriesOnly: Bool = false,
        includingHidden: Bool = false,
    ) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.creationDateKey],
            options: includingHidden ? [] : .skipsHiddenFiles,
        ) else { return 0 }

        var removed = 0
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            guard !directoriesOnly || entry.hasDirectoryPath,
                  let values = try? entry.resourceValues(forKeys: [.creationDateKey]),
                  let creationDate = values.creationDate,
                  creationDate < cutoff,
                  (try? FileManager.default.removeItem(at: entry)) != nil
            else { continue }

            removed += 1
        }
        return removed
    }
}

public enum Cache {
    public static let minimumAgeDays = 1
    public static let maximumAgeDays = 30
    public static let defaultAgeDays = 7

    public static func run(_ preferences: CachePreferences) {
        guard preferences.automaticCleanupEnabled else { return }

        let cutoff = Date(timeIntervalSinceNow: -TimeInterval(preferences.maxAgeDays) * 24 * 60 * 60)
        for policy in Temporary.Directory.allCases {
            StaleFiles.remove(
                in: Temporary.directory(for: policy),
                matchingPrefix: Temporary.productComponent,
                olderThan: cutoff,
            )
        }
    }
}

public enum Resilience {
    public static let crashHeartbeatInterval: TimeInterval = 5.0
    public static let crashHeartbeatTolerance: TimeInterval = 10.0
    public static let crashHeartbeatFileName = "heartbeat"
}
