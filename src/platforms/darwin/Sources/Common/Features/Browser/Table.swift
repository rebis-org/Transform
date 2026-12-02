public import Backend
package import SwiftUI
import Design
import Foundation
import Macros
import Shared

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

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

extension BrowserViewMode {
    private struct Row {
        let titleKey: String
        let symbolName: String
        let isAvailable: Bool
    }

    private var row: Row {
        switch self {
        case .list:
            Row(titleKey: "common.list", symbolName: "list.bullet", isAvailable: true)

        case .icon:
            Row(titleKey: "common.icon", symbolName: "square.grid.2x2", isAvailable: Self.supportsIcon)

        case .outline:
            Row(titleKey: "browser.outline", symbolName: "list.bullet.indent", isAvailable: true)

        case .column:
            Row(titleKey: "browser.column", symbolName: "rectangle.split.3x1", isAvailable: true)
        }
    }

    var titleKey: String {
        row.titleKey
    }

    var symbolName: String {
        row.symbolName
    }

    var isAvailable: Bool {
        row.isAvailable
    }

    static var availableCases: [Self] {
        allCases.filter(\.isAvailable)
    }

    private static var supportsIcon: Bool {
        if #available(macOS 14.4, iOS 17.0, *) { true } else { false }
    }
}

extension BrowserSearchMatchMode {
    var titleKey: String {
        switch self {
        case .automatic:
            "settings.window.tabbing.automatic"

        case .contains:
            "settings.contains"

        case .fuzzy:
            "settings.fuzzy"
        }
    }
}

struct EntryMenu {
    enum Item: String, CaseIterable {
        case open = "common.open"
        case install = "browser.installApplication"
        case copyPath = "browser.copyPath"
        case rename = "browser.renameEntry"
        case deletion = "common.delete"

        var isDestructive: Bool { self == .deletion }
    }

    let entry: Entry
    let isEditable: Bool
    let onOpen: (Entry) -> Void
    let onInstall: (Entry) -> Void
    let onRename: (Entry) -> Void
    let onDelete: (Entry) -> Void

    var items: [Item] {
        var items: [Item] = [.open]
        #if canImport(AppKit)
            if entry.isApplicationBundle { items.append(.install) }
        #endif
        items.append(.copyPath)
        if isEditable { items.append(contentsOf: [.rename, .deletion]) }
        return items
    }

    func isEnabled(_ item: Item) -> Bool {
        item != .open || entry.isDirectory
    }

    func title(_ item: Item) -> String {
        #localized(item.rawValue)
    }

    func perform(_ item: Item) {
        switch item {
        case .open:
            onOpen(entry)

        case .install:
            onInstall(entry)

        case .copyPath:
            copyPath(entry)

        case .rename:
            onRename(entry)

        case .deletion:
            onDelete(entry)
        }
    }
}

extension BrowserModel {
    func menu(for entry: Entry) -> EntryMenu {
        EntryMenu(
            entry: entry,
            isEditable: canEditEntries,
            onOpen: open,
            onInstall: installApplication,
            onRename: requestRename,
            onDelete: requestDeletion,
        )
    }
}

struct EntryContextMenu: View {
    let menu: EntryMenu

    var body: some View {
        ForEach(menu.items, id: \.rawValue) { item in
            Button(menu.title(item), role: item.isDestructive ? .destructive : nil) {
                menu.perform(item)
            }
            .disabled(!menu.isEnabled(item))
        }
    }
}

func copyPath(_ entry: Entry) {
    #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.path, forType: .string)
    #else
        UIPasteboard.general.string = entry.path
    #endif
}

extension Entry {
    public var localizedKindLabel: String {
        if isDirectory { return #localized("browser.folder") }

        return kind == nil ? #localized("menu.file") : kindLabel
    }

    struct EntryIcon: View {
        @Environment(\.hiddenItemDimmingOpacity)
        private var dimmingOpacity
        let entry: Entry

        var body: some View {
            Image(systemName: entry.displaySymbol ?? entry.iconName)
                .accessibilityHidden(true)
                .foregroundStyle(accent ?? (entry.isDirectory ? Color.accentColor : Color.secondary))
                .hiddenDimmed(entry.isHidden, opacity: Dimming.iconOpacity(dimming: dimmingOpacity))
        }

        private var accent: Color? {
            Palette.tag(entry.displayAccent)
        }
    }

    struct NameLabel: View {
        let entry: Entry
        let highlighted: AttributedString?

        var body: some View {
            HStack(spacing: 6) {
                ValueCell(entry.displayTitle, isHidden: entry.isHidden, highlighted: highlighted)
                if let badge = entry.displayBadge, !badge.isEmpty {
                    Text(verbatim: badge)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                        .lineLimit(1)
                }
            }
        }
    }

    struct NameCell: View {
        let entry: Entry
        let highlighted: AttributedString?

        var body: some View {
            ListRow(
                iconSpacing: 6,
                expands: false,
                icon: { EntryIcon(entry: entry) },
                title: { NameLabel(entry: entry, highlighted: highlighted) },
            )
        }
    }

    struct ValueCell: View {
        @Environment(\.hiddenItemDimmingOpacity)
        private var dimmingOpacity
        let text: String
        let isHidden: Bool
        let highlighted: AttributedString?

        init(_ text: String, isHidden: Bool, highlighted: AttributedString? = nil) {
            self.text = text
            self.isHidden = isHidden
            self.highlighted = highlighted
        }

        var body: some View {
            Group {
                if let highlighted {
                    Text(highlighted)
                } else {
                    Text(verbatim: text)
                }
            }
            .foregroundStyle(isHidden ? .secondary : .primary)
            .hiddenDimmed(isHidden, opacity: dimmingOpacity)
            .lineLimit(1)
            .truncationMode(.middle)
        }
    }
}

struct EntryRow: View {
    let entry: Entry
    let highlighted: AttributedString?
    let showsSize: Bool
    var indentation: CGFloat = 0

    var body: some View {
        HStack(spacing: Dimensions.Layout.small) {
            Entry.EntryIcon(entry: entry)
            Entry.ValueCell(entry.displayTitle, isHidden: entry.isHidden, highlighted: highlighted)
            Spacer(minLength: 0)
            if showsSize {
                Entry.ValueCell(Formatting.byteCount(entry.size), isHidden: entry.isHidden)
                    .layoutPriority(1)
            }
        }
        .padding(.leading, indentation)
        .contentShape(Rectangle())
    }
}

extension View {
    func entryMenu(_ model: BrowserModel, _ entry: Entry) -> some View {
        contextMenu { EntryContextMenu(menu: model.menu(for: entry)) }
    }

    func entryDoubleClick(_ model: BrowserModel, _ entry: Entry) -> some View {
        onTapGesture(count: 2) {
            guard entry.isDirectory else { return }

            model.open(entry)
        }
    }
}

@MemberwiseInit
package struct EntryInspector: View {
    @Bindable package var model: BrowserModel
    package let entry: Entry

    package var body: some View {
        let facts = EntryFacts(entry: entry, listing: model.state.allEntries)
        List {
            Section {
                InfoRow(#localized("common.path")) {
                    Text(entry.path)
                        .textSelection(.enabled)
                }
                InfoRow(#localized("common.kind")) {
                    Text(entry.localizedKindLabel)
                }
                InfoRow(#localized("common.size")) {
                    Text(entry.formattedSize)
                }
                if let compressedSize = entry.compressedSize {
                    InfoRow(#localized("browser.compressed")) {
                        Text(compressionText(compressedSize: compressedSize))
                    }
                }
                if let method = facts.method {
                    InfoRow(#localized("common.method")) {
                        Text(method)
                    }
                }
                InfoRow(#localized("common.modified")) {
                    Text(entry.formattedModificationDate)
                }
                InfoRow(#localized("options.encryption")) {
                    Text(#localized(facts.encrypted ? "browser.encrypted" : "browser.unencrypted"))
                }
                if let linkName = facts.linkName {
                    InfoRow(#localized("browser.linkTarget")) {
                        Text(linkName)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(entry.name)
    }

    private func compressionText(compressedSize: UInt64) -> String {
        guard let size = entry.size, size > 0 else {
            return Formatting.byteCount(compressedSize)
        }

        let fraction = min(1, Double(compressedSize) / Double(size))
        let percent = Int((fraction * 100).rounded())
        return "\(Formatting.byteCount(compressedSize)) (\(percent)%)"
    }
}

private struct EntryFacts {
    let method: String?
    let linkName: String?
    let encrypted: Bool

    init(entry: Entry, listing: [StdKitListedEntry]) {
        let prefix = entry.path + "/"
        var method: String?
        var linkName: String?
        var encrypted = false
        for row in listing where row.name == entry.path || row.name.hasPrefix(prefix) {
            if method == nil { method = row.compressionMethod }
            if linkName == nil { linkName = row.linkName }
            if !encrypted { encrypted = row.isEncrypted }
        }
        self.method = method
        self.linkName = linkName
        self.encrypted = encrypted
    }
}

private struct InfoRow<Value: View>: View {
    let label: Text
    @ContentBuilder let value: Value

    init(_ label: String, @ContentBuilder value: () -> Value) {
        self.label = Text(label)
        self.value = value()
    }

    var body: some View {
        LabeledContent {
            value.foregroundStyle(.secondary)
        } label: {
            label
        }
    }
}
