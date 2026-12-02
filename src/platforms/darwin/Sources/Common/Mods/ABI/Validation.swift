public import Foundation
import Macros

@MemberwiseInit(access: "private")
public struct ModsLimits: Sendable, Equatable {
    @usableFromInline var values: [Int]

    public static let defaults = Self(values: ModsLimitID.allCases.map { ModsABI.limit($0).initial })

    public static func effective(user: [String: Int], manifest: [String: Int]) -> Self {
        var columns = defaults.values
        for descriptor in ModsABI.limits {
            let chosen = user[descriptor.key] ?? descriptor.initial
            let declared = manifest[descriptor.key] ?? chosen
            columns[Int(descriptor.id.rawValue)] = descriptor.clamped(min(chosen, declared))
        }
        return Self(values: columns)
    }

    public static func normalize(_ tree: ModsJSON) -> Self {
        var columns = defaults.values
        for (key, value) in tree.objectValue ?? [:] {
            guard let id = ModsLimitID(key: key), let raw = value.integerValue else { continue }

            columns[Int(id.rawValue)] = ModsABI.limit(id).clamped(Int(clamping: raw))
        }
        return Self(values: columns)
    }

    public subscript(_ id: ModsLimitID) -> Int { values[Int(id.rawValue)] }

    public var entries: [String: Int] {
        Dictionary(uniqueKeysWithValues: ModsLimitID.allCases.map { id in
            (id.key, values[Int(id.rawValue)])
        })
    }

    public var tree: ModsJSON {
        .object(entries.mapValues { ModsJSON.integer(Int64($0)) })
    }
}

public enum ModsValidator {
    public static func status(of manifest: ModsManifest) -> ModsStatus? {
        guard manifest.schema == ModsABI.manifestSchema,
              manifest.abi.minimum <= ModsABI.version,
              manifest.abi.maximum >= ModsABI.version else {
            return .unsupported
        }
        guard validIdentifier(manifest.id),
              validName(manifest.name),
              validVersion(manifest.version),
              validEntry(manifest.entry) else {
            return .invalidRequest
        }

        return status(of: manifest.capabilities)
    }

    public static func status(of references: [ModsCapabilityRef]) -> ModsStatus? {
        for reference in references {
            guard let id = ModsCapabilityID(name: reference.capability) else { return .unsupported }

            let descriptor = ModsABI.capability(id)
            guard !descriptor.isReserved, descriptor.version == reference.version else {
                return .unsupported
            }
        }
        return nil
    }

    public static func status(of hello: ModsHello) -> ModsStatus? {
        guard hello.abi == ModsABI.version else { return .unsupported }
        guard !hello.hostVersion.isEmpty, !hello.capabilities.isEmpty else { return .invalidRequest }
        guard hello.capabilities.count == ModsABI.active.count else { return .unsupported }

        let names = hello.capabilities.map(\.capability)
        guard Set(names).count == names.count else { return .invalidRequest }

        return status(of: hello.capabilities)
    }

    public static func validIdentifier(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= Grammar.identifierBytes,
              let first = bytes.first, let last = bytes.last,
              ASCII.isLetterOrDigit(first), ASCII.isLetterOrDigit(last) else { return false }

        var previous: UInt8?
        for byte in bytes {
            if ASCII.isSeparator(byte) {
                guard let previous, !ASCII.isSeparator(previous) else { return false }
            } else {
                guard ASCII.isLetterOrDigit(byte) else { return false }
            }
            previous = byte
        }
        return true
    }

    public static func validName(_ value: String) -> Bool {
        let bound = ModsABI.limit(.labelBytes).maximum
        return !value.isEmpty && value.utf8.count <= bound && value.utf8.allSatisfy(ASCII.isPrintable)
    }

    public static func validVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, ASCII.all(parts[0], ASCII.isDigit), ASCII.all(parts[1], ASCII.isDigit) else {
            return false
        }

        let core = parts[2].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard ASCII.all(core[0], ASCII.isDigit) else { return false }
        guard core.count == 2 else { return true }

        return validSuffix(core[1])
    }

    public static func validEntry(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("/"), value.utf8.count <= Grammar.entryBytes else { return false }

        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && !part.contains("\\") && !part.contains(":")
                && part.utf8.allSatisfy(ASCII.isPrintable)
        }
    }

    private static func validSuffix(_ value: Substring) -> Bool {
        let segments = value.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "-" }
        return !segments.isEmpty && segments.allSatisfy { segment in
            !segment.isEmpty && segment.utf8.allSatisfy(ASCII.isAlphaNumeric)
        }
    }
}

private enum Grammar {
    static let identifierBytes = 64
    static let entryBytes = 512
}

private enum ASCII {
    static func isDigit(_ byte: UInt8) -> Bool { (0x30 ... 0x39).contains(byte) }

    static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (0x61 ... 0x7A).contains(byte) || isDigit(byte)
    }

    static func isAlphaNumeric(_ byte: UInt8) -> Bool {
        isLetterOrDigit(byte) || (0x41 ... 0x5A).contains(byte)
    }

    static func isSeparator(_ byte: UInt8) -> Bool { byte == 0x2E || byte == 0x2D }

    static func isPrintable(_ byte: UInt8) -> Bool { byte >= 0x20 && byte != 0x7F }

    static func all(_ value: Substring, _ rule: (UInt8) -> Bool) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy(rule)
    }
}

public enum ModsWasmLimits {
    private static let pageBytes: UInt64 = 65_536
    private static let magic: [UInt8] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]

    public static func validate(_ source: Data, limitBytes: Int) -> ModsStatus? {
        guard limitBytes >= 0 else { return .invalidRequest }
        guard source.starts(with: magic) else { return .invalidData }

        var reader = Reader(source)
        reader.index = magic.count

        while true {
            guard let id = reader.byte() else { break }
            guard let size = reader.unsigned(), let end = reader.offset(by: Int(size)) else { return .invalidData }

            if id == 5 {
                var section = reader
                section.end = end
                if let refusal = memoryLimit(&section, limitBytes: limitBytes) {
                    return refusal
                }
            }
            reader.index = end
        }
        return nil
    }

    private static func memoryLimit(_ reader: inout Reader, limitBytes: Int) -> ModsStatus? {
        guard let count = reader.unsigned() else { return .invalidData }

        for _ in 0 ..< count {
            guard let flags = reader.unsigned(), reader.unsigned() != nil, flags & 1 != 0, let declared = reader.unsigned() else { return .invalidData }

            if UInt64(declared) * pageBytes > UInt64(limitBytes) {
                return .resourceLimit
            }
        }
        return nil
    }

    private struct Reader {
        let bytes: Data
        var index = 0
        var end: Int

        init(_ bytes: Data) {
            self.bytes = bytes
            end = bytes.count
        }

        mutating func byte() -> UInt8? {
            guard index < end else { return nil }

            defer { index += 1 }
            return bytes[index]
        }

        mutating func unsigned() -> UInt32? {
            var result: UInt32 = 0
            var shift: UInt32 = 0
            while shift < 32 {
                guard let byte = byte() else { return nil }

                let payload = UInt32(byte & 0x7F)
                if shift == 28, payload > 0x0F { return nil }

                result |= payload << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        func offset(by count: Int) -> Int? {
            let next = index + count
            return next <= end ? next : nil
        }
    }
}
