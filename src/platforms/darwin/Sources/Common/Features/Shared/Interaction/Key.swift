import Macros

#if canImport(AppKit)
    public import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@MemberwiseInit
@MemberwiseEquatable
public struct CommandKey: Hashable, Sendable {
    public var character: Character
    public var modifiers: CommandModifiers = []

    @EqualityExcluded public var keyCode: UInt16?
}

public enum CommandKeyScheme: String, Codable, CaseIterable, Sendable {
    case finder = "finder"
    case commander = "commander"
}

@MemberwiseInit
public struct CommandModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public static let shift = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
}

extension CommandKey {
    public init?(token: String) {
        let parts = token.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last else { return nil }

        var modifiers: CommandModifiers = []
        for part in parts.dropLast() {
            guard let modifier = CommandModifiers(token: part) else { return nil }

            modifiers.insert(modifier)
        }
        guard let character = Character(named: last) else { return nil }

        self.init(character: character, modifiers: modifiers)
    }

    public var token: String {
        (modifiers.tokens + [Self.storedName(for: character) ?? String(character)]).joined(separator: "+")
    }
}

extension CommandModifiers {
    private struct Modifier: Sendable {
        let flag: CommandModifiers
        let token: String
        let aliases: [String]
        let glyph: Character

        #if canImport(AppKit)
            private static let menuFlags: [CommandModifiers: NSEvent.ModifierFlags] = [
                .command: .command,
                .shift: .shift,
                .option: .option,
                .control: .control,
            ]

            var menuFlag: NSEvent.ModifierFlags {
                Self.menuFlags[flag] ?? []
            }
        #endif
    }

    private static let modifiers: [Modifier] = [
        Modifier(flag: .command, token: "cmd", aliases: ["command"], glyph: "⌘"),
        Modifier(flag: .shift, token: "shift", aliases: [], glyph: "⇧"),
        Modifier(flag: .option, token: "opt", aliases: ["alt", "option"], glyph: "⌥"),
        Modifier(flag: .control, token: "ctrl", aliases: ["control"], glyph: "⌃"),
    ]

    public init?(token: String) {
        guard let modifier = Self.modifiers.first(where: {
            $0.token == token || $0.aliases.contains(token)
        }) else { return nil }

        self = modifier.flag
    }

    public var tokens: [String] {
        Self.modifiers.filter { contains($0.flag) }.map(\.token)
    }

    func displayGlyphs() -> String {
        String(Self.modifiers.reversed().filter { contains($0.flag) }.map(\.glyph))
    }

    #if canImport(AppKit)
        var menuFlags: NSEvent.ModifierFlags {
            Self.modifiers.reduce(into: []) { flags, modifier in
                if contains(modifier.flag) {
                    flags.insert(modifier.menuFlag)
                }
            }
        }

        public init(_ flags: NSEvent.ModifierFlags) {
            self = Self.modifiers.reduce(into: []) { result, modifier in
                if flags.contains(modifier.menuFlag) {
                    result.insert(modifier.flag)
                }
            }
        }
    #endif
}

extension CommandKey {
    public var displayText: String {
        modifiers.displayGlyphs() + (Self.displayName(for: character) ?? String(character).uppercased())
    }

    #if canImport(AppKit)
        public var menuModifierFlags: NSEvent.ModifierFlags {
            modifiers.menuFlags
        }
    #endif
}

#if canImport(AppKit)
    extension CommandKey {
        public init?(event: NSEvent) {
            let typed = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers
            guard let character = typed?.first else {
                return nil
            }

            self.init(
                character: character,
                modifiers: CommandModifiers(event.modifierFlags),
                keyCode: event.keyCode,
            )
        }
    }
#endif

extension CommandKey {
    private struct NamedKey: Sendable {
        let character: Character
        let stored: String
        let display: String
        let aliases: [String]
    }

    private static let namedKeys: [NamedKey] = {
        let keys: [NamedKey] = [
            .init(character: "\r", stored: "return", display: "↩", aliases: ["enter"]),
            .init(character: "\t", stored: "tab", display: "⇥", aliases: []),
            .init(character: " ", stored: "space", display: "Space", aliases: []),
            .init(character: "+", stored: "plus", display: "+", aliases: []),
            .init(character: "\u{7F}", stored: "delete", display: "⌫", aliases: ["backspace"]),
            .init(character: "\u{F728}", stored: "forwarddelete", display: "⌦", aliases: ["del"]),
            .init(character: "\u{1B}", stored: "esc", display: "⎋", aliases: ["escape"]),
            .init(character: "\u{F700}", stored: "up", display: "↑", aliases: ["uparrow"]),
            .init(character: "\u{F701}", stored: "down", display: "↓", aliases: ["downarrow"]),
            .init(character: "\u{F702}", stored: "left", display: "←", aliases: ["leftarrow"]),
            .init(character: "\u{F703}", stored: "right", display: "→", aliases: ["rightarrow"]),
            .init(character: "\u{F729}", stored: "home", display: "Home", aliases: []),
            .init(character: "\u{F72B}", stored: "end", display: "End", aliases: []),
            .init(character: "\u{F72C}", stored: "pageup", display: "Page Up", aliases: []),
            .init(character: "\u{F72D}", stored: "pagedown", display: "Page Down", aliases: []),
        ]
        return keys + (1 ... 12).compactMap { index in
            UnicodeScalar(0xF704 + index - 1).map {
                NamedKey(character: Character($0), stored: "f\(index)", display: "F\(index)", aliases: [])
            }
        }
    }()

    private static let storedNames: [Character: String] = Dictionary(
        uniqueKeysWithValues: namedKeys.map { ($0.character, $0.stored) },
    )

    private static let displayNames: [Character: String] = Dictionary(
        uniqueKeysWithValues: namedKeys.map { ($0.character, $0.display) },
    )

    private static let namedCharacters: [String: Character] = {
        var characters: [String: Character] = [:]
        for key in namedKeys {
            characters[key.stored] = key.character
            for alias in key.aliases {
                characters[alias] = key.character
            }
        }
        return characters
    }()

    static func storedName(for character: Character) -> String? {
        storedNames[character]
    }

    static func displayName(for character: Character) -> String? {
        displayNames[character]
    }

    static func character(named name: String) -> Character? {
        namedCharacters[name]
    }
}

extension Character {
    init?(named name: String) {
        if let character = CommandKey.character(named: name) {
            self = character
            return
        }
        guard name.count == 1, let character = name.first else { return nil }

        self = character
    }
}
