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
        guard let key = arguments.first else { throw Contract.localizedNeedsKey }

        let values = arguments.tail
        guard Substitution(rawValue: values.count) != nil else {
            throw Contract.localizedTooManyValues
        }

        if let literal = key.as(StringLiteralExprSyntax.self)?.representedLiteralValue {
            guard let declared = localizedKeyTable.substitution(of: literal) else {
                throw Contract.localizedUnknown(literal, nearest: localizedKeyTable.nearest(to: literal))
            }
            guard declared.rawValue == values.count else {
                throw Contract.localizedArity(literal, declared: declared.rawValue, passed: values.count)
            }
        }

        let parts = [key.trimmedDescription] + values.map(\.trimmedDescription)
        return "\(raw: "Localization.resolve(" + parts.joined(separator: ", ") + ")")"
    }
}
