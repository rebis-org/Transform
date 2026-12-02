import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

public struct Contract: Error, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

struct ContractMessage: DiagnosticMessage {
    let message: String
    let diagnosticID: MessageID
    var severity: DiagnosticSeverity { .error }
}

struct ContractFixIt: FixItMessage {
    let message: String
    let fixItID: MessageID
}

extension Contract {
    func diagnose(
        at node: some SyntaxProtocol,
        in context: some MacroExpansionContext,
        fixIts: [FixIt] = [],
    ) {
        context.diagnose(
            Diagnostic(
                node: node,
                message: ContractMessage(
                    message: message,
                    diagnosticID: MessageID(domain: "TransformMacro", id: "contract"),
                ),
                fixIts: fixIts,
            ),
        )
    }
}

func exclusionFixIt(for declaration: VariableDeclSyntax) -> FixIt {
    let start = declaration.positionAfterSkippingLeadingTrivia
    return FixIt(
        message: ContractFixIt(
            message: "Add @EqualityExcluded",
            fixItID: MessageID(domain: "TransformMacro", id: "excludeMember"),
        ),
        changes: [.replaceText(range: start ..< start, with: "@EqualityExcluded ", in: Syntax(declaration))],
    )
}
