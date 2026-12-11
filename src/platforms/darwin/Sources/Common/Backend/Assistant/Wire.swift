public import Foundation
import Macros

@MemberwiseInit
public struct AssistantTurn: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var content: String
}

@MemberwiseInit
public struct AssistantContext: Equatable, Sendable {
    public var systemPrompt: String
    public var history: [AssistantTurn]
}

extension AssistantTurn.Role {
    var wireName: String {
        switch self {
        case .user:
            "user"

        case .assistant:
            "assistant"
        }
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

    public func merging(_ other: Self) -> Self {
        Self(
            nameContains: other.nameContains ?? nameContains,
            pathExtensions: other.pathExtensions ?? pathExtensions,
            minBytes: other.minBytes ?? minBytes,
            maxBytes: other.maxBytes ?? maxBytes,
            modifiedWithinDays: other.modifiedWithinDays ?? modifiedWithinDays,
            includeDirectories: other.includeDirectories ?? includeDirectories,
            includeFiles: other.includeFiles ?? includeFiles,
        )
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

        var spelling: (type: String, summary: String) {
            switch self {
            case .nameContains:
                ("string", "substring the entry name must contain")

            case .pathExtensions:
                ("array of strings without dots", "file extensions to keep")

            case .maxBytes:
                ("integer", "maximum entry size in bytes")

            case .minBytes:
                ("integer", "minimum entry size in bytes")

            case .modifiedWithinDays:
                ("integer", "only entries modified within this many days")

            case .includeDirectories:
                ("boolean", "whether directories may be included")

            case .includeFiles:
                ("boolean", "whether regular files may be included")
            }
        }
    }

    static var fieldGuide: String {
        Field.allCases
            .lazy.map { "\"\($0.rawValue)\" (\($0.spelling.type)) \($0.spelling.summary)" }
            .joined(separator: ", ")
    }

    static func extractionPrompt(localeIdentifier: String) -> String {
        """
        Extract archive entry filter criteria from the user's request. Reply with one bare JSON object and nothing else: no prose, no code fences. Fields (all optional): \(fieldGuide). Set only fields the request actually constrains. \(ByteUnit.guide) If the request constrains nothing, reply {}. Request languages may vary; interpret them in \(localeIdentifier) context.
        """
    }

    static var guidedExtractionPrompt: String {
        """
        Extract archive entry filter criteria from the user's request. Fill only the fields the request actually constrains; leave the rest unset. \(ByteUnit.guide) A request that constrains nothing yields an empty result.
        """
    }
}

private struct ByteUnit: Equatable {
    static let rows = [
        Self(1, "B"),
        Self(1 << 10, "KB"),
        Self(1 << 20, "MB"),
        Self(1 << 30, "GB"),
    ]

    let factor: Int64
    let symbol: String

    private init(_ factor: Int64, _ symbol: String) {
        self.factor = factor
        self.symbol = symbol
    }

    static var guide: String {
        "Sizes: "
            + rows
            .dropFirst()
            .lazy.map { "1 \($0.symbol) = \($0.factor) bytes" }
            .joined(separator: ", ")
            + "."
    }

    static func bytes(in text: some StringProtocol) -> Int64? {
        let lowered = text.lowercased()
        for row in rows.reversed() where lowered.hasSuffix(row.symbol.lowercased()) {
            guard let number = Double(lowered.dropLast(row.symbol.count)) else { return nil }

            return count(number * Double(row.factor))
        }
        guard let number = Double(lowered) else { return nil }

        return count(number)
    }

    private static func count(_ bytes: Double) -> Int64? {
        guard bytes.isFinite, bytes >= 0, bytes < 9.2e18 else { return nil }

        return Int64(bytes)
    }
}

public enum ArchiveFilterQuery {
    public struct Parsed: Equatable, Sendable {
        public var spec: ArchiveFilterSpec
        public var plainText: String
    }

    public static func parse(_ query: String) -> Parsed {
        var spec = ArchiveFilterSpec()
        var plain: [String] = []
        for token in tokens(of: query) {
            if let value = value(after: "name", in: token) {
                spec.nameContains = value
            } else if let value = value(after: "ext", in: token) {
                let extensions = value
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
                if extensions.isEmpty {
                    plain.append(token)
                } else {
                    spec.pathExtensions = (spec.pathExtensions ?? []) + extensions
                }
            } else if let bound = sizeBound(in: token) {
                switch bound.relation {
                case .atLeast:
                    spec.minBytes = bound.bytes

                case .atMost:
                    spec.maxBytes = bound.bytes

                case .exact:
                    spec.minBytes = bound.bytes
                    spec.maxBytes = bound.bytes
                }
            } else if let days = modifiedWithinDays(in: token) {
                spec.modifiedWithinDays = days
            } else {
                plain.append(token)
            }
        }
        return Parsed(spec: spec, plainText: plain.joined(separator: " "))
    }

    private static func tokens(of query: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        for character in query {
            if character == "\"" {
                quoted.toggle()
                continue
            }
            if character.isWhitespace, !quoted {
                if !current.isEmpty { result.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func value(after key: String, in token: String) -> String? {
        let prefix = key + ":"
        guard token.count > prefix.count,
              token.prefix(prefix.count).lowercased() == prefix
        else { return nil }

        return String(token.dropFirst(prefix.count))
    }

    private enum Relation: Sendable {
        case atLeast
        case atMost
        case exact
    }

    private struct SizeBound: Sendable {
        var relation: Relation
        var bytes: Int64
    }

    private static func sizeBound(in token: String) -> SizeBound? {
        guard let body = value(after: "size", in: token), let first = body.first
        else { return nil }

        let relation: Relation
        let digits: Substring
        switch first {
        case ">":
            relation = .atLeast
            digits = body.dropFirst()

        case "<":
            relation = .atMost
            digits = body.dropFirst()

        default:
            relation = .exact
            digits = body[...]
        }
        guard let bytes = ByteUnit.bytes(in: digits) else { return nil }

        return SizeBound(relation: relation, bytes: bytes)
    }

    private static func modifiedWithinDays(in token: String) -> Int? {
        guard let body = value(after: "mtime", in: token),
              body.first == "<"
        else { return nil }

        return parseDays(body.dropFirst())
    }

    private static func parseDays(_ text: some StringProtocol) -> Int? {
        let lowered = text.lowercased()
        if lowered.hasSuffix("w") {
            guard let weeks = Int(lowered.dropLast()), weeks >= 0, weeks <= Int.max / 7
            else { return nil }

            return weeks * 7
        }
        let digits = lowered.hasSuffix("d") ? lowered.dropLast() : lowered[...]
        guard let days = Int(digits), days >= 0 else { return nil }

        return days
    }
}

struct ChatPayload: Encodable {
    struct Message: Encodable {
        var role: String
        var content: String
    }

    var model: String
    var messages: [Message]
    var temperature: Double
    var maxTokens: Int?

    enum CodingKeys: String, CodingKey {
        case model = "model"
        case messages = "messages"
        case temperature = "temperature"
        case maxTokens = "max_tokens"
    }

    static func messages(for context: AssistantContext) -> [Message] {
        [Message(role: "system", content: context.systemPrompt)]
            + context.history.map { Message(role: $0.role.wireName, content: $0.content) }
    }
}

struct ChatReply: Decodable {
    struct Choice: Decodable {
        var message: Message
    }

    struct Message: Decodable {
        var content: String
    }

    var choices: [Choice]
}

struct ModelList: Decodable {
    struct Entry: Decodable {
        var id: String
    }

    var data: [Entry]
}

extension AssistantClient {
    static let responseTerminators = [
        "<|im_end|>",
        "<|im_start|>",
        "<|eot_id|>",
        "<|endoftext|>",
        "</s>",
    ]

    static func trimmingResponseTerminators(_ text: String) -> String {
        var trimmed = text
        while true {
            let stripped = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let terminator = responseTerminators.first(where: { stripped.hasSuffix($0) }) else {
                return stripped
            }

            trimmed = String(stripped.dropLast(terminator.count))
        }
    }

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

    static func stream(
        _ work: @escaping @Sendable (AsyncThrowingStream<String, any Error>.Continuation) async throws -> Void,
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = OwnedTask.run(priority: .userInitiated) {
                do {
                    try await work(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
