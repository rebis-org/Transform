public import SwiftSyntax
public import SwiftSyntaxMacros
import SwiftParser
import SwiftSyntaxBuilder

public struct LocalizedMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in _: some MacroExpansionContext,
    ) throws(Contract) -> ExprSyntax {
        let arguments = AttributeArguments(node.arguments)
        guard let key = arguments.first else { throw Contract("#localized needs a catalog key.") }

        let values = arguments.tail
        guard Substitution(rawValue: values.count) != nil else {
            throw Contract("#localized accepts at most two values.")
        }

        if let literal = key.as(StringLiteralExprSyntax.self)?.representedLiteralValue {
            guard let declared = localizedKeyTable.substitution(of: literal) else {
                let nearest = localizedKeyTable.nearest(to: literal).map { "; '\($0)' is nearest" } ?? ""
                throw Contract("'\(literal)' is not a catalog key\(nearest).")
            }
            guard declared.rawValue == values.count else {
                throw Contract("'\(literal)' declares \(declared.rawValue) value(s); the call passes \(values.count).")
            }
        }

        let parts = [key.trimmedDescription] + values.map(\.trimmedDescription)
        return "\(raw: "Localization.resolve(" + parts.joined(separator: ", ") + ")")"
    }
}
