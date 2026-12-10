package import SwiftUI
import Backend
import Design
import Macros
import Shared

extension Array where Element: Identifiable {
    func matchingIndices(_ predicate: (Element) -> Bool) -> [Int] {
        indices.filter { predicate(self[$0]) }
    }

    mutating func moveMatching(_ predicate: (Element) -> Bool, from: Int, to: Int) {
        let positions = matchingIndices(predicate)
        guard positions.indices.contains(from), to >= 0, to <= positions.count else { return }

        var values = positions.map { self[$0] }
        let item = values.remove(at: from)
        let insertion = Swift.min(Swift.max(to > from ? to - 1 : to, 0), values.count)
        values.insert(item, at: insertion)

        var cursor = 0
        for index in indices where predicate(self[index]) {
            self[index] = values[cursor]
            cursor += 1
        }
    }

    mutating func moveMatching(id: Element.ID, by offset: Int, where predicate: (Element) -> Bool) {
        let positions = matchingIndices(predicate)
        guard let from = positions.firstIndex(where: { self[$0].id == id }) else { return }

        let destination = offset < 0 ? from - 1 : from + 2
        guard destination >= 0, destination <= positions.count else { return }

        moveMatching(predicate, from: from, to: destination)
    }
}

@MemberwiseInit
package struct ItemOrderEditor: View {
    let items: [String]
    let itemsBinding: Binding<[String]>
    let candidates: [String]
    let label: (String) -> String
    var addItemTitle: LocalizedStringResource = "settings.shortcuts.addItem"
    var isForced: Bool = false
    var emptyFootnote: LocalizedStringResource?
    let identifierPrefix: String

    package var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { index, token in
            ItemOrderRow(
                title: label(token),
                index: index,
                token: token,
                identifier: "\(identifierPrefix).\(token)",
                items: itemsBinding,
                isForced: isForced,
            )
        }

        if !candidates.isEmpty {
            Menu {
                ForEach(candidates, id: \.self) { token in
                    Button(label(token)) {
                        var current = itemsBinding.wrappedValue
                        current.append(token)
                        itemsBinding.wrappedValue = current
                    }
                    .accessibilityIdentifier("\(identifierPrefix).add.\(token)")
                }
            } label: {
                Label {
                    Text(Localization.resource(addItemTitle))
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .disabled(isForced)
            .accessibilityIdentifier("\(identifierPrefix).add")
        }

        if let emptyFootnote, items.isEmpty {
            Text(Localization.resource(emptyFootnote))
                .font(.caption)
        }
    }
}

private struct ItemOrderRow: View {
    let title: String
    let index: Int
    let token: String
    let identifier: String
    @Binding var items: [String]
    var isForced = false

    private var currentIndex: Int? {
        guard items.indices.contains(index), items[index] == token else { return nil }

        return index
    }

    private func move(by offset: Int) {
        guard let current = currentIndex, items.indices.contains(current + offset) else { return }

        items.swapAt(current, current + offset)
    }

    private func remove() {
        guard let current = currentIndex else { return }

        items.remove(at: current)
    }

    var body: some View {
        ValueRow(Text(verbatim: title)) {
            HStack(alignment: .firstTextBaseline, spacing: Dimensions.Layout.base) {
                RowReorderButtons(
                    canMoveUp: !isForced && (currentIndex.map { $0 > 0 } ?? false),
                    canMoveDown: !isForced && (currentIndex.map { $0 < items.count - 1 } ?? false),
                    onUp: { move(by: -1) },
                    onDown: { move(by: 1) },
                    identifierPrefix: identifier,
                )

                Button(action: remove) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .disabled(isForced)
                .accessibilityLabel(#localized("settings.shortcuts.remove"))
                .accessibilityIdentifier("\(identifier).remove")
            }
        }
    }
}
