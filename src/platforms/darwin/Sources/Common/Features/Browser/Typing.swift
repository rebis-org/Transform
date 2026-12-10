import SwiftUI

struct TypeSelectBuffer {
    private var prefix = ""
    private var lastStroke = ContinuousClock.now
    private static let window = Duration.milliseconds(700)

    mutating func accept(_ press: KeyPress) -> String? {
        accept(character: press.characters.first, modifiers: press.modifiers)
    }

    mutating func accept(character: Character?, modifiers: EventModifiers) -> String? {
        guard modifiers.isDisjoint(with: [.command, .control, .option]),
              let character,
              Self.isTitleText(character)
        else { return nil }

        let now = ContinuousClock.now
        if now - lastStroke > Self.window { prefix.removeAll() }

        lastStroke = now
        prefix.append(character)
        return prefix
    }

    static func isTitleText(_ character: Character) -> Bool {
        !character.isWhitespace
            && character.unicodeScalars.allSatisfy { scalar in
                let category = scalar.properties.generalCategory
                return category != .control && category != .format && category != .privateUse
            }
    }
}

struct BrowserSelectionKeys: ViewModifier {
    let model: BrowserModel
    @State private var typeSelect = TypeSelectBuffer()

    func body(content: Content) -> some View {
        content
            .onKeyPress("a", phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }

                model.selectAll()
                return .handled
            }
            .onKeyPress { press in
                guard let prefix = typeSelect.accept(press) else { return .ignored }

                return model.selectNextTitle(matching: prefix) ? .handled : .ignored
            }
    }
}

extension View {
    func browserSelectionKeys(model: BrowserModel) -> some View {
        modifier(BrowserSelectionKeys(model: model))
    }
}
