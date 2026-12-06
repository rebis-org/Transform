public import Foundation

public struct Node: Hashable, Sendable {
    public var entry: Entry
    public var ordinal: UInt64?
    public var children: [Self] = []
    public var containerArchiveData: Data?
    public var containerArchiveFormat: Format?

    public init(
        entry: Entry,
        ordinal: UInt64? = nil,
        children: [Self] = [],
        containerArchiveData: Data? = nil,
        containerArchiveFormat: Format? = nil,
    ) {
        self.entry = entry
        self.ordinal = ordinal
        self.children = children
        self.containerArchiveData = containerArchiveData
        self.containerArchiveFormat = containerArchiveFormat
    }

    public init(
        name: String,
        path: String,
        kind: StdKitArchiveEntryKind? = nil,
        isDirectory: Bool,
        isHidden: Bool,
        size: UInt64? = nil,
        compressedSize: UInt64? = nil,
        ordinal: UInt64? = nil,
        modificationTime: UInt64? = nil,
        children: [Self] = [],
        containerArchiveData: Data? = nil,
        containerArchiveFormat: Format? = nil,
    ) {
        self.init(
            entry: Entry(
                path: path,
                name: name,
                kind: kind,
                isDirectory: isDirectory,
                isHidden: isHidden,
                size: size,
                compressedSize: compressedSize,
                modificationTime: modificationTime,
            ),
            ordinal: ordinal,
            children: children,
            containerArchiveData: containerArchiveData,
            containerArchiveFormat: containerArchiveFormat,
        )
    }

    public var name: String { entry.name }
    public var path: String { entry.path }
    public var kind: StdKitArchiveEntryKind? { entry.kind }
    public var isDirectory: Bool { entry.isDirectory }
    public var isHidden: Bool { entry.isHidden }
    public var size: UInt64? { entry.size }
    public var compressedSize: UInt64? { entry.compressedSize }
    public var modificationTime: UInt64? { entry.modificationTime }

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

    public func withChildren(_ children: [Self]) -> Self {
        var copy = self
        copy.children = children
        return copy
    }

    public func first(where predicate: (Self) -> Bool) -> Self? {
        if predicate(self) {
            return self
        }
        return Self.first(in: children, where: predicate)
    }

    public static func first(in nodes: [Self], where predicate: (Self) -> Bool) -> Self? {
        for node in nodes {
            if let found = node.first(where: predicate) {
                return found
            }
        }
        return nil
    }
}
