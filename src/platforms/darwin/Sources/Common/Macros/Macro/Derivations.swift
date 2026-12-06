public import SwiftSyntax
public import SwiftSyntaxMacros
import SwiftDiagnostics

enum InitializerPolicy {
    case client, memberwise
}

struct InitializerPlan {
    let parameters: [String]
    let assignments: [String]
    let access: AccessLevel

    init(_ declaration: DeclarationFacts, policy: InitializerPolicy, access: AccessLevel = .public) throws(Contract) {
        try declaration.requireIdentifiers()
        var parameters: [String] = []
        var assignments: [String] = []
        for member in declaration.members where member.isStored {
            guard !member.isConditional else {
                throw Contract.conditionalMember(member.name ?? member.pattern.text)
            }
            guard let name = member.name, let type = member.type else {
                throw policy == .client
                    ? Contract.clientRequiresSendable(member.name ?? member.pattern.text)
                    : Contract.explicitType(member.name ?? member.pattern.text)
            }

            if policy == .client {
                guard !member.isLet else { throw Contract.clientRequiresVar(name) }
                guard member.shape.isSendableClosure else { throw Contract.clientRequiresSendable(name) }
            } else if member.isLet, member.initializer != nil {
                continue
            }

            let defaulted = member.initializer.map { " = \($0.trimmedDescription)" }
                ?? (policy == .memberwise && member.shape.isOptional ? " = nil" : "")
            let escaping = member.shape.isClosure && !member.shape.isOptional ? "@escaping " : ""
            parameters.append("\(name): \(escaping)\(type.trimmedDescription)\(defaulted)")
            assignments.append("self.\(name) = \(name)")
        }
        guard !parameters.isEmpty else {
            throw policy == .client ? Contract.clientEmpty : Contract.memberwiseEmpty
        }

        self.parameters = parameters
        self.assignments = assignments
        self.access = access
    }

    var text: String {
        """
        \(access.modifier)init(
            \(parameters.joined(separator: ",\n    ")),
        ) {
            \(assignments.joined(separator: "\n    "))
        }
        """
    }
}

public struct ClientMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        try [Emit.declaration(InitializerPlan(DeclarationFacts(declaration), policy: .client).text)]
    }
}

public struct MemberwiseInitMacro: MemberMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let name = try AttributeArguments(node).string("access") ?? "public"
        guard let access = AccessLevel(rawValue: name), access != .open else {
            throw Contract.invalidAccess(name)
        }

        return try [
            Emit.declaration(
                InitializerPlan(DeclarationFacts(declaration), policy: .memberwise, access: access).text,
            ),
        ]
    }
}

public struct MemberwiseEquatableMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let facts = DeclarationFacts(declaration)
        try facts.requireIdentifiers()
        guard facts.kind.isStruct || facts.kind.isClass else { throw Contract.memberwiseNotStructOrClass }
        guard facts.inherited.contains("Equatable") || facts.inherited.contains("Hashable") else {
            throw Contract.memberwiseNeedsEquatableOrHashable
        }

        var compared: [String] = []
        for member in facts.members where member.isStored {
            guard !member.isConditional else {
                throw Contract.conditionalMember(member.name ?? member.pattern.text)
            }
            guard let name = member.name, !member.ownsInvalidation, !member.has("EqualityExcluded") else { continue }
            guard !member.shape.isClosure else {
                Contract.closureMember(name).diagnose(
                    at: member.node,
                    in: context,
                    fixIts: [exclusionFixIt(for: member.node)],
                )
                continue
            }

            compared.append(name)
        }

        let staticAccess = facts.access.requirementModifier(forStatic: true)
        var planned = [GeneratedDeclaration("==", equalityDecl(compared, access: staticAccess))]
        if facts.inherited.contains("Hashable") {
            planned.append(GeneratedDeclaration("hash", hashingDecl(compared, access: facts.access.requirementModifier(forStatic: false))))
        }
        return try Emit.resolve(planned, declared: facts.declaredNames)
    }
}

private func equalityDecl(_ names: [String], access: String) -> String {
    guard !names.isEmpty else { return "\(access)static func == (_: Self, _: Self) -> Bool {\n    true\n}" }

    let comparisons = names.lazy.map { "lhs.\($0) == rhs.\($0)" }.joined(separator: "\n        && ")
    return "\(access)static func == (lhs: Self, rhs: Self) -> Bool {\n    \(comparisons)\n}"
}

private func hashingDecl(_ names: [String], access: String) -> String {
    guard !names.isEmpty else { return "\(access)func hash(into _: inout Hasher) {}" }

    let combinations = names.lazy.map { "hasher.combine(\($0))" }.joined(separator: "\n    ")
    return "\(access)func hash(into hasher: inout Hasher) {\n    \(combinations)\n}"
}

public struct CaseIdentifiableMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let facts = DeclarationFacts(declaration)
        guard facts.kind.isEnum else { throw Contract.caseNotEnum }
        guard facts.inherited.contains("Identifiable") else { throw Contract.caseNeedsIdentifiable }

        if let conditional = facts.conditionalCases.first {
            throw Contract.conditionalMember(conditional)
        }
        guard !facts.enumCases.isEmpty else { throw Contract.caseNeedsCase }

        let rows = facts.enumCases.map { "case .\($0): \"\($0)\"" }
        let body = rows.joined(separator: "\n    ")
        let source = "\(facts.access.requirementModifier(forStatic: false))var id: String {\n    switch self {\n    \(body)\n    }\n}"
        return try Emit.resolve([GeneratedDeclaration("id", source)], declared: facts.declaredNames)
    }
}

public struct TransitionTableMacro: MemberMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let types = AttributeFacts(node).genericArguments
        guard types.count == 2 else { throw Contract.transitionNeedsTypeArguments }

        let facts = DeclarationFacts(declaration)
        guard let rows = facts.members.first(where: { $0.name == "rows" }) else {
            throw Contract.transitionNeedsRows
        }
        guard !rows.isConditional else { throw Contract.conditionalMember("rows") }
        guard let elements = rows.initializer?.as(ArrayExprSyntax.self)?.elements, !elements.isEmpty else {
            throw Contract.transitionNeedsRows
        }

        var phases: [String: [String]] = [:]
        var order: [String] = []
        var seen: Set<String> = []
        for element in elements {
            guard let row = rowParts(of: element.expression) else { throw Contract.transitionRowShape }
            guard seen.insert("\(row.phase)|\(row.event)").inserted else {
                Contract.duplicateTransitionRow.diagnose(at: element.expression, in: context)
                continue
            }

            if phases[row.phase] == nil { order.append(row.phase) }
            phases[row.phase, default: []].append("\(row.event): \(row.next)")
        }

        let entries = order.compactMap { phase -> String? in
            phases[phase].map { "\(phase): [\($0.joined(separator: ", "))]" }
        }
        let lookup = entries.joined(separator: ",\n    ")
        let head = types[0]
        let event = types[1]
        let lookupSource = [
            "\(facts.access.modifier(forStatic: true))static let lookup: [\(head): [\(event): \(head)]] = [",
            "    \(lookup)",
            "]",
        ].joined(separator: "\n")
        let nextSource = [
            "\(facts.access.modifier)static func next(for phase: \(head), event: \(event)) -> \(head)? {",
            "    lookup[phase]?[event]",
            "}",
        ].joined(separator: "\n")
        let parts = [
            facts.declaredNames.contains("lookup") ? nil : lookupSource,
            facts.declaredNames.contains("next") ? nil : nextSource,
        ].compactMap(\.self)
        return parts.isEmpty ? [] : [Emit.declaration(parts.joined(separator: "\n\n"))]
    }
}

private struct TransitionRow {
    let phase: String
    let event: String
    let next: String
}

private func rowParts(of expression: ExprSyntax) -> TransitionRow? {
    guard let call = expression.as(FunctionCallExprSyntax.self), call.arguments.count == 3 else { return nil }

    func part(_ label: String) -> String? {
        call.arguments.first { $0.label?.text == label }?.expression.trimmedDescription
    }
    guard let phase = part("phase"), let event = part("event"), let next = part("next") else { return nil }

    return TransitionRow(phase: phase, event: event, next: next)
}
