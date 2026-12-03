public import Foundation
internal import kernel

public struct Path: Hashable, Comparable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible, Codable {
    public let string: String

    public init(string: String) {
        guard let canonical = Self(string) else {
            preconditionFailure("Path must be absolute: \(string)")
        }

        self = canonical
    }

    public init?(_ text: some StringProtocol) {
        guard text.first == "/" else { return nil }

        var components = text.split(separator: "/")
        if components.starts(with: ["private", "var", "automount"]) {
            components.removeFirst(3)
        } else if components.starts(with: ["var", "automount"]) {
            components.removeFirst(2)
        } else if components.first == "private" {
            components.removeFirst(1)
        }
        string = Self.join("/", components)
    }

    public init?(url: URL) {
        guard url.scheme == "file" else { return nil }

        self.init(url.fileSystemPath)
    }

    public var description: String {
        string
    }

    public var debugDescription: String {
        "Path(\(string))"
    }

    public var url: URL {
        URL(filePath: string, directoryHint: string.hasSuffix("/") ? .isDirectory : .notDirectory)
    }

    private func compoundSuffix() -> String? {
        let folded = string.lowercased()
        var longest: String?
        for index in 0 ..< kernel_compound_suffix_count() {
            let suffix = unsafe String(cString: kernel_compound_suffix(index))
            guard folded.hasSuffix(suffix), suffix.count > (longest?.count ?? 0) else { continue }

            longest = suffix
        }

        return longest.map { String($0.dropFirst()) }
    }

    public var `extension`: String {
        if let compound = compoundSuffix() {
            return compound
        }
        guard let slash = string.lastIndex(of: "/"),
              let dot = string.lastIndex(of: "."),
              slash < dot, dot != string.index(after: slash)
        else { return "" }

        return String(string[string.index(after: dot)...])
    }

    public var components: [String] {
        string.split(separator: "/").map(String.init)
    }

    public func contains(_ other: some StringProtocol) -> Bool {
        guard let candidate = Self(other) else { return false }

        return candidate.components.starts(with: components)
    }

    public func appending(component: some StringProtocol) -> Self {
        appending(components: CollectionOfOne(component))
    }

    public func appending(components: some Sequence<some StringProtocol>) -> Self {
        Self(string: Self.join(string, components.flatMap { $0.split(separator: "/") }))
    }

    public static func / (lhs: Self, rhs: some StringProtocol) -> Self {
        lhs.appending(component: rhs)
    }

    public func relative(to base: Self) -> String {
        let pathComponents = components
        let baseComponents = base.components
        if pathComponents.starts(with: baseComponents) {
            return pathComponents.dropFirst(baseComponents.count).joined(separator: "/")
        }
        let common = zip(pathComponents, baseComponents).prefix { $0.0 == $0.1 }.count
        return
            (Array(repeating: "..", count: baseComponents.count - common)
                    + pathComponents.dropFirst(common)).joined(separator: "/")
    }

    public func baseName(dropExtension: Bool = false) -> String {
        let component =
            string.lastIndex(of: "/")
                .map { String(string[string.index(after: $0)...]) }
                ?? string
        guard dropExtension else { return component }

        let ext = `extension`
        return ext.isEmpty ? component : String(component.dropLast(ext.count + 1))
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.string < rhs.string
    }

    private static func join(_ prefix: String, _ components: some Sequence<some StringProtocol>) -> String {
        assert(prefix.first == "/")
        var result = prefix
        for component in components {
            assert(!component.contains("/"))
            switch component {
            case "..":
                if let index = result.lastIndex(of: "/"), index != result.startIndex {
                    result = String(result[result.startIndex ..< index])
                } else {
                    result = "/"
                }

            case ".":
                break

            default:
                result = result == "/" ? "/\(component)" : "\(result)/\(component)"
            }
        }
        return result
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let path = Self(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Path is not absolute: \(raw)",
            )
        }

        string = path.string
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

extension URL {
    public var fileSystemPath: String {
        let spelled = path(percentEncoded: false)
        guard spelled.count > 1, spelled.hasSuffix("/") else { return spelled }

        return String(spelled.dropLast())
    }
}
