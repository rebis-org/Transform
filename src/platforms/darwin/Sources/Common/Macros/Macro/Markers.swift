public import SwiftSyntax
public import SwiftSyntaxMacros

public struct MarkerMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let attribute = AttributeFacts(node)
        guard let variable = declaration.as(VariableDeclSyntax.self) else {
            throw Contract("`@\(attribute.name)` applies to a stored property.")
        }

        let members = MemberFacts.rows(of: variable)
        guard attribute.name != "StorageKey" else {
            guard members.allSatisfy(\.isPlainStored) else {
                throw Contract("`@\(attribute.name)` applies to a stored property.")
            }
            guard members.allSatisfy({ !$0.isLet }) else {
                throw Contract("@StorageKey requires a var.")
            }
            guard let expression = attribute.arguments.first,
                  expression.as(DeclReferenceExprSyntax.self) != nil
                  || expression.as(MemberAccessExprSyntax.self).map({ $0.base != nil }) == true
            else { throw Contract("@StorageKey requires a key expression.") }

            return []
        }
        guard members.allSatisfy(\.hasStorage) else {
            throw Contract("`@\(attribute.name)` applies to a stored property.")
        }

        return []
    }
}
