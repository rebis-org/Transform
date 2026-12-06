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
            throw Contract.markerNeedsStoredProperty(attribute.name)
        }

        let members = MemberFacts.rows(of: variable)
        guard attribute.name != "StorageKey" else {
            guard members.allSatisfy({ !$0.isStatic && !$0.hasAccessors }) else {
                throw Contract.markerNeedsStoredProperty(attribute.name)
            }
            guard members.allSatisfy({ !$0.isLet }) else {
                throw Contract.storageKeyNeedsVar
            }
            guard let expression = attribute.arguments.first,
                  expression.as(DeclReferenceExprSyntax.self) != nil
                  || expression.as(MemberAccessExprSyntax.self).map({ $0.base != nil }) == true
            else { throw Contract.storageKeyNeedsExpression }

            return []
        }
        guard members.allSatisfy(\.hasStorage) else {
            throw Contract.markerNeedsStoredProperty(attribute.name)
        }

        return []
    }
}
