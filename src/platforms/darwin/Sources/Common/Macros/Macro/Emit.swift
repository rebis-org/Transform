import SwiftSyntax
import SwiftSyntaxBuilder

struct GeneratedDeclaration {
    let name: String
    let text: String
    let required: Bool

    init(_ name: String, _ text: String, required: Bool = false) {
        self.name = name
        self.text = text
        self.required = required
    }
}

enum Emit {
    static func declaration(_ source: String) -> DeclSyntax { "\(raw: source)" }

    static func stringLiteral(_ value: String) -> String { String(reflecting: value) }

    static func resolve(_ planned: [GeneratedDeclaration], declared: Set<String>) throws -> [DeclSyntax] {
        try planned.compactMap { row in
            guard declared.contains(row.name) else { return declaration(row.text) }
            guard !row.required else { throw Contract.declaredRequiredMember(row.name) }

            return nil
        }
    }
}
