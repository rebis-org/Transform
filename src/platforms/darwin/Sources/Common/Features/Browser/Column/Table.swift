import Backend
import Foundation
import Macros
import SwiftUI

@CaseIdentifiable
enum BrowserColumn: String, CaseIterable, Identifiable {
    case name = "name"
    case size = "size"
    case kind = "kind"
    case modified = "modified"
    case compressed = "compressed"

    private struct Row {
        let titleKey: String
        let visibility: WritableKeyPath<BrowserPreferences, Bool>
        let defaultWidth: Double
        let sortKey: Sort.Key
        let keyPath: PartialKeyPath<Entry>
        let comparator: (SortOrder) -> KeyPathComparator<Entry>
        let text: (Entry) -> String
    }

    private var row: Row {
        switch self {
        case .name:
            Row(
                titleKey: "common.name",
                visibility: \.showsNameColumn,
                defaultWidth: 280,
                sortKey: .name,
                keyPath: \.name,
                comparator: { KeyPathComparator(\.name, comparator: .localizedStandard, order: $0) },
                text: { $0.name },
            )

        case .size:
            Row(
                titleKey: "common.size",
                visibility: \.showsSizeColumn,
                defaultWidth: 100,
                sortKey: .size,
                keyPath: \.sortSize,
                comparator: { KeyPathComparator(\.sortSize, order: $0) },
                text: { $0.formattedSize },
            )

        case .kind:
            Row(
                titleKey: "common.kind",
                visibility: \.showsKindColumn,
                defaultWidth: 120,
                sortKey: .kind,
                keyPath: \.localizedKindLabel,
                comparator: { KeyPathComparator(\.localizedKindLabel, order: $0) },
                text: { $0.localizedKindLabel },
            )

        case .modified:
            Row(
                titleKey: "common.modified",
                visibility: \.showsModifiedColumn,
                defaultWidth: 180,
                sortKey: .date,
                keyPath: \.sortDate,
                comparator: { KeyPathComparator(\.sortDate, order: $0) },
                text: { $0.formattedModificationDate },
            )

        case .compressed:
            Row(
                titleKey: "browser.compressed",
                visibility: \.showsCompressedColumn,
                defaultWidth: 120,
                sortKey: .compressed,
                keyPath: \.sortCompressedSize,
                comparator: { KeyPathComparator(\.sortCompressedSize, order: $0) },
                text: { $0.formattedCompressedSize },
            )
        }
    }

    var titleKey: String {
        row.titleKey
    }

    var visibility: WritableKeyPath<BrowserPreferences, Bool> {
        row.visibility
    }

    var defaultWidth: Double {
        row.defaultWidth
    }

    var sortKey: Sort.Key {
        row.sortKey
    }

    func comparator(order: SortOrder = .forward) -> KeyPathComparator<Entry> {
        row.comparator(order)
    }

    func text(for entry: borrowing Entry) -> String {
        row.text(entry)
    }

    static func column(for comparator: KeyPathComparator<Entry>) -> Self? {
        allCases.first { $0.row.keyPath == comparator.keyPath }
    }

    static func column(for key: Sort.Key) -> Self {
        allCases.first { $0.row.sortKey == key } ?? .name
    }
}

extension Sort.Key {
    var titleKey: String {
        column.titleKey
    }

    var column: BrowserColumn {
        BrowserColumn.column(for: self)
    }
}
