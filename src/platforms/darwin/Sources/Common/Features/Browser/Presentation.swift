public import Backend
import Design
import Foundation
import Macros
import Shared
import SwiftUI

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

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
