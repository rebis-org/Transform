import Foundation
import Macros

@MemberwiseInit
public struct Entry: Equatable, Identifiable, Sendable {
    public var id: ArchiveEntryID {
        ArchiveEntryID(path)
    }

    public var path: String
    public var name: String
    public var kind: StdKitArchiveEntryKind?
    public var isDirectory: Bool
    public var isHidden: Bool
    public var size: UInt64?
    public var compressedSize: UInt64?
    public var modificationTime: UInt64?
    public var displayLabel: String?
    public var displaySymbol: String?
    public var displayBadge: String?
    public var displayAccent: String?

    public var displayTitle: String {
        displayLabel ?? name
    }

    public var isApplicationBundle: Bool {
        isDirectory && name.hasSuffix(".app")
    }

    @MemberwiseInit
    public struct DisplayPreferences: Sendable {
        public var sortKey: Sort.Key
        public var sortAscending: Bool
        public var showsHiddenFiles: Bool
        public var groupsDirectoriesFirst: Bool
    }
}

extension Entry {
    public var sortDate: UInt64 {
        Self.sortValue(modificationTime)
    }

    public var sortSize: UInt64 {
        Self.sortValue(size)
    }

    public var sortCompressedSize: UInt64 {
        Self.sortValue(compressedSize)
    }

    private static func sortValue(_ value: UInt64?) -> UInt64 {
        value.map { min($0, .max - 1) + 1 } ?? 0
    }

    public var iconName: String {
        if isDirectory { "folder" } else { "doc" }
    }

    public var kindLabel: String {
        kind?.rawValue.capitalized ?? "menu.file"
    }

    public var formattedSize: String {
        Formatting.byteCount(size)
    }

    public var formattedCompressedSize: String {
        compressedSize.map(Formatting.byteCount) ?? ""
    }

    public var formattedModificationDate: String {
        Formatting.modificationDate(modificationTime)
    }
}
