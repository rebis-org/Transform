import Foundation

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
        guard token.count > key.count + 1,
              token.prefix(key.count).lowercased() == key
        else { return nil }

        let colon = token.index(token.startIndex, offsetBy: key.count)
        guard token[colon] == ":" else { return nil }

        let value = token[token.index(after: colon)...]
        return value.isEmpty ? nil : String(value)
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

extension ArchiveFilterSpec {
    public func merging(_ other: ArchiveFilterSpec) -> ArchiveFilterSpec {
        ArchiveFilterSpec(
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
