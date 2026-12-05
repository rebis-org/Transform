public import Foundation
import Macros

@MemberwiseInit
public struct Node: Hashable, Sendable {
    public let name: String
    public let path: String
    public let kind: StdKitArchiveEntryKind?
    public let isDirectory: Bool
    public let isHidden: Bool
    public let size: UInt64?
    public let compressedSize: UInt64?
    public let ordinal: UInt64?
    public let modificationTime: UInt64?
    public var children: [Self] = []
    public var containerArchiveData: Data?
    public var containerArchiveFormat: Format?

    public var isArchiveEntry: Bool {
        fileFormat != nil
    }

    public var fileFormat: Format? {
        guard !isDirectory else { return nil }

        let format = Format(url: URL(filePath: name, directoryHint: .notDirectory))
        return format?.isContainer == true ? format : nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path == rhs.path
    }

    public func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(path)
    }
}

extension Node {
    public func withChildren(_ children: [Node]) -> Node {
        var copy = self
        copy.children = children
        return copy
    }

    public func first(where predicate: (Node) -> Bool) -> Node? {
        if predicate(self) {
            return self
        }
        return Self.first(in: children, where: predicate)
    }

    public static func first(in nodes: [Node], where predicate: (Node) -> Bool) -> Node? {
        for node in nodes {
            if let found = node.first(where: predicate) {
                return found
            }
        }
        return nil
    }

    public var entry: Entry {
        Entry(
            path: path,
            name: name,
            kind: kind,
            isDirectory: isDirectory,
            isHidden: isHidden,
            size: size,
            compressedSize: compressedSize,
            modificationTime: modificationTime,
        )
    }
}
