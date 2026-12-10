import Backend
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

@available(macOS 14.4, iOS 17, *)
struct BrowserIcon: View {
    let model: BrowserModel
    @FocusState private var focusedEntryID: ArchiveEntryID?
    @State private var columnCount = 1

    private var spacing: CGFloat { Dimensions.Layout.section }
    private var cellWidth: CGFloat {
        max(Dimensions.BrowserIconCell.width, CGFloat(model.preferences.iconSize) + 32)
    }

    private var cellHeight: CGFloat {
        max(Dimensions.BrowserIconCell.height, CGFloat(model.preferences.iconSize) + 48)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: spacing),
                    count: columnCount,
                ),
                spacing: spacing,
            ) {
                ForEach(model.displayEntries) { entry in
                    IconItem(
                        model: model,
                        entry: entry,
                        highlighted: model.highlightedName(entry.displayTitle),
                        isSelected: model.state.selectedEntry?.id == entry.id,
                        width: cellWidth,
                        height: cellHeight,
                    )
                    .equatable()
                    .focused($focusedEntryID, equals: entry.id)
                    .focusEffectDisabled()
                }
            }
            .padding(Dimensions.Layout.spacious)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            let available = max(0, width - 2 * Dimensions.Layout.spacious)
            columnCount = max(1, Int((available + spacing) / (cellWidth + spacing)))
        }
        .onKeyPress(.leftArrow) {
            moveFocus(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveFocus(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveFocus(by: -columnCount)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveFocus(by: columnCount)
            return .handled
        }
        .onKeyPress(.return) {
            openFocusedEntry()
            return .handled
        }
        .browserSelectionKeys(model: model)
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
    }

    private var anchorID: ArchiveEntryID? {
        focusedEntryID ?? model.state.selectedEntry?.id
    }

    private func moveFocus(by offset: Int) {
        let entries = model.displayEntries
        guard !entries.isEmpty else { return }

        let currentIndex = entries.firstIndex { $0.id == anchorID } ?? 0
        let targetIndex = min(max(0, currentIndex + offset), entries.count - 1)
        guard targetIndex != currentIndex else { return }

        let entry = entries[targetIndex]
        focusedEntryID = entry.id
        model.select(entry)
    }

    private func openFocusedEntry() {
        guard let entry = model.displayEntries.first(where: { $0.id == anchorID }),
              entry.isDirectory
        else { return }

        model.open(entry)
    }
}

@available(macOS 14.4, iOS 17, *)
@MemberwiseEquatable
private struct IconItem: View, Equatable {
    @EqualityExcluded let model: BrowserModel
    let entry: Entry
    let highlighted: AttributedString?
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Button {
            model.select(entry)
        } label: {
            VStack(spacing: Dimensions.Layout.small) {
                Entry.EntryIcon(entry: entry)
                    .font(.system(size: CGFloat(model.preferences.iconSize) * 0.56))

                Entry.NameLabel(entry: entry, highlighted: highlighted)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: width, height: height)
            .padding(Dimensions.Layout.small)
            .animatableHighlight(
                isActive: isSelected,
                color: Wash.active,
                opacity: Wash.emphasis,
                shape: RoundedRectangle(cornerRadius: Dimensions.Radius.control),
            )
            .animation(Motion.highlight.respectingReduceMotion, value: isSelected)
            .clipShape(RoundedRectangle(cornerRadius: Dimensions.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .entryMenu(model, entry)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            model.open(entry)
        })
        .accessibilityAction(.default) {
            if entry.isDirectory {
                model.open(entry)
            } else {
                model.select(entry)
            }
        }
    }
}
