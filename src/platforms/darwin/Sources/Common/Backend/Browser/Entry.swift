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

public enum ArchiveEntryVisibility {
    public static func isHiddenName(_ name: String) -> Bool {
        isHidden(name)
    }

    public static func isHiddenPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { isHidden($0) }
    }

    private static func isHidden(_ name: some StringProtocol) -> Bool {
        name.hasPrefix(".") && name != "." && name != ".."
    }
}

public enum Sort {
    @CaseIdentifiable
    public enum Key: String, Codable, CaseIterable, Identifiable, Sendable {
        case name = "name"
        case size = "size"
        case date = "date"
        case kind = "kind"
        case compressed = "compressed"
    }

    public enum Order {
        public static func comparator<Element>(
            _ key: Sort.Key,
            ascending: Bool,
            name: KeyPath<Element, String>,
            size: KeyPath<Element, UInt64?>,
            modificationTime: KeyPath<Element, UInt64?>,
            kind: KeyPath<Element, StdKitArchiveEntryKind?>? = nil,
            compressedSize: KeyPath<Element, UInt64?>? = nil,
        ) -> (Element, Element) -> Bool {
            let ordered: (Element, Element) -> Bool = switch key {
            case .name:
                { $0[keyPath: name].localizedStandardCompare($1[keyPath: name]) == .orderedAscending }

            case .size:
                ascendingBy(size)

            case .date:
                ascendingBy(modificationTime)

            case .kind:
                ascendingKind(kind)

            case .compressed:
                compressedSize.map { ascendingBy($0) } ?? { _, _ in false }
            }
            return ascending ? ordered : { ordered($1, $0) }
        }

        static func tied<Element>(
            _ base: @escaping (Element, Element) -> Bool,
            path: KeyPath<Element, String>,
        ) -> (Element, Element) -> Bool {
            { lhs, rhs in
                if base(lhs, rhs) { return true }
                if base(rhs, lhs) { return false }
                return lhs[keyPath: path] < rhs[keyPath: path]
            }
        }

        static func natural<Element>(
            name: KeyPath<Element, String>,
            path: KeyPath<Element, String>,
        ) -> (Element, Element) -> Bool {
            tied(
                { $0[keyPath: name].localizedStandardCompare($1[keyPath: name]) == .orderedAscending },
                path: path,
            )
        }

        public static func groupingDirectoriesFirst<Element>(
            isDirectory: KeyPath<Element, Bool>,
            then base: @escaping (Element, Element) -> Bool,
        ) -> (Element, Element) -> Bool {
            { lhs, rhs in
                if lhs[keyPath: isDirectory] != rhs[keyPath: isDirectory] {
                    return lhs[keyPath: isDirectory]
                }
                return base(lhs, rhs)
            }
        }

        private static func ascendingBy<Element>(
            _ key: KeyPath<Element, some Comparable?>,
        ) -> (Element, Element) -> Bool {
            { lhs, rhs in
                switch (lhs[keyPath: key], rhs[keyPath: key]) {
                case (_, nil):
                    false

                case (nil, _):
                    true

                case let (left?, right?):
                    left < right
                }
            }
        }

        private static func ascendingKind<Element>(
            _ key: KeyPath<Element, StdKitArchiveEntryKind?>?,
        ) -> (Element, Element) -> Bool {
            guard let key else { return { _, _ in false } }

            return {
                ($0[keyPath: key]?.rawValue ?? "")
                    .localizedStandardCompare($1[keyPath: key]?.rawValue ?? "") == .orderedAscending
            }
        }
    }
}
