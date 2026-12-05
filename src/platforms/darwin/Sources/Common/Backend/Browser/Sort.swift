import Foundation
import Macros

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
