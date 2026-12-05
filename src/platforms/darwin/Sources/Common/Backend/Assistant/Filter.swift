public import Foundation
import Macros

enum ByteUnit: CaseIterable {
    case byte
    case kilobyte
    case megabyte
    case gigabyte

    var factor: Int64 {
        switch self {
        case .byte:
            1

        case .kilobyte:
            1 << 10

        case .megabyte:
            1 << 20

        case .gigabyte:
            1 << 30
        }
    }

    var symbol: String {
        switch self {
        case .byte:
            "B"

        case .kilobyte:
            "KB"

        case .megabyte:
            "MB"

        case .gigabyte:
            "GB"
        }
    }

    private var suffix: String {
        symbol.lowercased()
    }

    static var guide: String {
        "Sizes: "
            + allCases
            .filter { $0 != .byte }
            .lazy.map { "1 \($0.symbol) = \($0.factor) bytes" }
            .joined(separator: ", ")
            + "."
    }

    static func bytes(in text: some StringProtocol) -> Int64? {
        let lowered = text.lowercased()
        for unit in allCases.reversed() where lowered.hasSuffix(unit.suffix) {
            guard let number = Double(lowered.dropLast(unit.suffix.count)) else { return nil }

            return byteCount(number * Double(unit.factor))
        }
        guard let number = Double(lowered) else { return nil }

        return byteCount(number)
    }

    private static func byteCount(_ bytes: Double) -> Int64? {
        guard bytes.isFinite, bytes >= 0, bytes < 9.2e18 else { return nil }

        return Int64(bytes)
    }
}

@MemberwiseInit
public struct ArchiveFilterSpec: Codable, Equatable, Sendable {
    public var nameContains: String?
    public var pathExtensions: [String]?
    public var minBytes: Int64?
    public var maxBytes: Int64?
    public var modifiedWithinDays: Int?
    public var includeDirectories: Bool?
    public var includeFiles: Bool?

    public var isEmpty: Bool {
        nameContains == nil
            && pathExtensions == nil
            && minBytes == nil
            && maxBytes == nil
            && modifiedWithinDays == nil
            && includeDirectories == nil
            && includeFiles == nil
    }

    public func matches(
        name: String,
        size: Int64,
        isDirectory: Bool,
        modificationDate: Date?,
        now: Date,
    ) -> Bool {
        if let nameContains, !name.localizedCaseInsensitiveContains(nameContains) {
            return false
        }
        if let pathExtensions {
            guard let dot = name.lastIndex(of: ".") else { return false }

            let ext = name[name.index(after: dot)...]
            guard !ext.isEmpty,
                  pathExtensions.contains(where: { $0.caseInsensitiveCompare(String(ext)) == .orderedSame })
            else { return false }
        }
        if let minBytes, size < minBytes { return false }
        if let maxBytes, size > maxBytes { return false }
        if let modifiedWithinDays, let modificationDate {
            let cutoff = now.addingTimeInterval(-TimeInterval(modifiedWithinDays) * 24 * 60 * 60)
            guard modificationDate >= cutoff else { return false }
        }
        if isDirectory {
            if includeDirectories == false { return false }
        } else {
            if includeFiles == false { return false }
        }
        return true
    }
}

extension ArchiveFilterSpec {
    enum Field: String, CaseIterable {
        case nameContains = "nameContains"
        case pathExtensions = "pathExtensions"
        case maxBytes = "maxBytes"
        case minBytes = "minBytes"
        case modifiedWithinDays = "modifiedWithinDays"
        case includeDirectories = "includeDirectories"
        case includeFiles = "includeFiles"

        var type: String {
            switch self {
            case .nameContains:
                "string"

            case .pathExtensions:
                "array of strings without dots"

            case .maxBytes, .minBytes, .modifiedWithinDays:
                "integer"

            case .includeDirectories, .includeFiles:
                "boolean"
            }
        }

        var summary: String {
            switch self {
            case .nameContains:
                "substring the entry name must contain"

            case .pathExtensions:
                "file extensions to keep"

            case .minBytes:
                "minimum entry size in bytes"

            case .maxBytes:
                "maximum entry size in bytes"

            case .modifiedWithinDays:
                "only entries modified within this many days"

            case .includeDirectories:
                "whether directories may be included"

            case .includeFiles:
                "whether regular files may be included"
            }
        }
    }

    static var fieldGuide: String {
        Field.allCases
            .lazy.map { "\"\($0.rawValue)\" (\($0.type)) \($0.summary)" }
            .joined(separator: ", ")
    }

    static func extractionPrompt(localeIdentifier: String) -> String {
        """
        Extract archive entry filter criteria from the user's request. Reply with one bare JSON object and nothing else: no prose, no code fences. Fields (all optional): \(fieldGuide). Set only fields the request actually constrains. \(ByteUnit.guide) If the request constrains nothing, reply {}. Request languages may vary; interpret them in \(localeIdentifier) context.
        """
    }
}

extension AssistantClient {
    static func decodeFilter(_ text: String) throws -> ArchiveFilterSpec {
        let cleaned = trimmingResponseTerminators(text)
            .replacing("```json", with: "")
            .replacing("```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = cleaned.data(using: .utf8),
              let spec = try? JSONDecoder().decode(ArchiveFilterSpec.self, from: data)
        else {
            throw AssistantFailure.malformedReply
        }

        return spec
    }
}
