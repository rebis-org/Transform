import SwiftParser
import SwiftSyntax

enum AccessLevel: String {
    case `private` = "private"
    case `fileprivate` = "fileprivate"
    case `internal` = "internal"
    case package = "package"
    case `public` = "public"
    case open = "open"

    private static let spellings: [Keyword: Self] = [
        .open: .open,
        .public: .public,
        .package: .package,
        .fileprivate: .fileprivate,
        .private: .private,
        .internal: .internal,
    ]

    init(_ modifiers: DeclModifierListSyntax) {
        for modifier in modifiers {
            guard case let .keyword(keyword) = modifier.name.tokenKind,
                  let level = Self.spellings[keyword]
            else { continue }

            self = level
            return
        }
        self = .internal
    }

    var modifier: String { if self == .internal { "" } else { rawValue + " " } }

    func modifier(forStatic isStatic: Bool) -> String {
        if isStatic, self == .open { "public " } else { modifier }
    }

    func requirementModifier(forStatic isStatic: Bool) -> String {
        if self == .private { return "fileprivate " }
        return modifier(forStatic: isStatic)
    }
}

enum Pattern {
    case identifier(String)
    case other(String)

    init(_ node: PatternSyntax) {
        self = node.as(IdentifierPatternSyntax.self)
            .map { .identifier($0.identifier.text) } ?? .other(node.trimmedDescription)
    }

    var name: String? {
        if case let .identifier(name) = self { return name }
        return nil
    }

    var text: String {
        switch self {
        case let .identifier(name):
            name

        case let .other(text):
            text
        }
    }
}

struct TypeShape {
    let isOptional: Bool
    let isClosure: Bool
    let isSendable: Bool

    init(_ node: TypeSyntax?) {
        isOptional = node.map(Self.isOptional(_:)) ?? false

        var current = node
        var sendable = false
        var closure = false
        while let type = current {
            switch type.as(TypeSyntaxEnum.self) {
            case let .attributedType(attributed):
                sendable = sendable || attributed.attributes.facts.contains { $0.name == "Sendable" }
                current = attributed.baseType

            case let .optionalType(optional):
                current = optional.wrappedType

            case let .implicitlyUnwrappedOptionalType(optional):
                current = optional.wrappedType

            default:
                closure = type.is(FunctionTypeSyntax.self)
                current = nil
            }
        }
        isClosure = closure
        isSendable = sendable
    }

    var isSendableClosure: Bool { isSendable && isClosure }

    private static func isOptional(_ node: TypeSyntax) -> Bool {
        switch node.as(TypeSyntaxEnum.self) {
        case .implicitlyUnwrappedOptionalType, .optionalType:
            true

        default:
            baseName(node) == "Optional"
        }
    }

    static func genericArgument(in description: String?) -> String? {
        guard let description, let open = description.firstIndex(of: "<") else { return nil }

        var depth = 0
        var index = open
        let start = description.index(after: open)
        while index < description.endIndex {
            switch description[index] {
            case "<":
                depth += 1

            case ">":
                if index > start, description[description.index(before: index)] == "-" { break }
                depth -= 1
                if depth == 0 { return String(description[start ..< index]) }

            default:
                break
            }
            index = description.index(after: index)
        }
        return nil
    }

    static func isPreferenceKey(_ type: TypeSyntax?) -> Bool {
        guard let type else { return false }

        return switch type.as(TypeSyntaxEnum.self) {
        case .identifierType, .memberType:
            baseName(type) == "PreferenceKey"

        case let .optionalType(optional):
            isPreferenceKey(optional.wrappedType)

        case let .implicitlyUnwrappedOptionalType(optional):
            isPreferenceKey(optional.wrappedType)

        case let .attributedType(attributed):
            isPreferenceKey(attributed.baseType)

        default:
            false
        }
    }

    private static func baseName(_ type: TypeSyntax) -> String? {
        switch type.as(TypeSyntaxEnum.self) {
        case let .identifierType(identifier):
            identifier.name.text

        case let .memberType(member):
            member.name.text

        default:
            nil
        }
    }

    static func isPreferenceKeyCall(_ initializer: ExprSyntax?) -> Bool {
        guard let call = initializer?.as(FunctionCallExprSyntax.self) else { return false }

        return callBaseName(call.calledExpression) == "PreferenceKey"
    }

    private static func callBaseName(_ expression: ExprSyntax?) -> String? {
        switch expression?.as(ExprSyntaxEnum.self) {
        case let .declReferenceExpr(reference):
            reference.baseName.text

        case let .genericSpecializationExpr(specialization):
            Self.callBaseName(specialization.expression)

        case let .memberAccessExpr(member):
            member.declName.baseName.text

        default:
            nil
        }
    }

    static func lastSegment(_ description: String) -> String {
        description.split(separator: ".").last.map(String.init) ?? description
    }
}

struct AttributeArguments {
    let elements: [LabeledExprSyntax]

    init(_ list: LabeledExprListSyntax?) {
        elements = list.map(Array.init) ?? []
    }

    init(_ node: AttributeSyntax) {
        if case let .argumentList(list) = node.arguments {
            elements = Array(list)
        } else {
            elements = []
        }
    }

    var first: ExprSyntax? { elements.first?.expression }
    var tail: [ExprSyntax] { elements.dropFirst().map(\.expression) }

    func string(_ label: String?) throws(Contract) -> String? {
        let argument = label.map { value in elements.first { $0.label?.text == value } }
            ?? elements.first { $0.label == nil }
        guard let argument else { return nil }
        guard let literal = argument.expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue else {
            throw Contract("A string literal is required for `\(label ?? "argument")`.")
        }

        return literal
    }

    func bool(_ label: String) throws(Contract) -> Bool {
        guard let argument = elements.first(where: { $0.label?.text == label }) else {
            guard elements.isEmpty else { throw Contract("The attribute has no `\(label)` argument.") }

            return false
        }
        guard let literal = argument.expression.as(BooleanLiteralExprSyntax.self) else {
            throw Contract("PreferenceDomain requires a Boolean literal for `\(label)`.")
        }

        return literal.literal.text == "true"
    }
}

struct AttributeFacts {
    let name: String
    let arguments: AttributeArguments
    let genericArguments: [String]

    init(_ node: AttributeSyntax) {
        name = TypeShape.lastSegment(node.attributeName.trimmedDescription)
        arguments = AttributeArguments(node)
        genericArguments = node.attributeName.as(IdentifierTypeSyntax.self)?
            .genericArgumentClause?.arguments.map(\.argument.trimmedDescription) ?? []
    }

    func literal(_ label: String? = nil) -> String? { try? arguments.string(label) }
}

extension AttributeListSyntax {
    var facts: [AttributeFacts] {
        compactMap { element in
            guard case let .attribute(attribute) = element else { return nil }

            return AttributeFacts(attribute)
        }
    }
}

private let invalidationOwners: Set<String> = [
    "State", "StateObject", "ObservedObject", "Environment", "EnvironmentObject",
    "FocusState", "GestureState", "Namespace", "ScaledMetric",
]

enum MemberStorage {
    case stored
    case observed
    case computed
}

struct MemberFacts {
    let node: VariableDeclSyntax
    let pattern: Pattern
    let name: String?
    let type: TypeSyntax?
    let shape: TypeShape
    let initializer: ExprSyntax?
    let isLet: Bool
    let isStatic: Bool
    let storage: MemberStorage
    let attributes: [AttributeFacts]
    let attributeNames: Set<String>
    let isConditional: Bool

    var hasStorage: Bool { storage != .computed }
    var isStored: Bool { !isStatic && storage != .computed }
    var isPlainStored: Bool { !isStatic && storage == .stored }
    var ownsInvalidation: Bool { !attributeNames.isDisjoint(with: invalidationOwners) }

    func has(_ attribute: String) -> Bool { attributeNames.contains(attribute) }
    func attribute(_ named: String) -> AttributeFacts? { attributes.first { $0.name == named } }

    func requireUnconditional() throws(Contract) {
        guard !isConditional else { throw Contract("`\(name ?? pattern.text)` is inside a #if clause.") }
    }

    static func rows(of variable: VariableDeclSyntax, isConditional: Bool = false) -> [Self] {
        let isStatic = variable.modifiers.contains { $0.name.tokenKind == .keyword(.static) }
        let isLet = variable.bindingSpecifier.tokenKind == .keyword(.let)
        let attributes = variable.attributes.facts
        let attributeNames = Set(attributes.map(\.name))
        return variable.bindings.map { binding in
            let type = binding.typeAnnotation?.type
            let pattern = Pattern(binding.pattern)
            return Self(
                node: variable,
                pattern: pattern,
                name: pattern.name,
                type: type,
                shape: TypeShape(type),
                initializer: binding.initializer?.value,
                isLet: isLet,
                isStatic: isStatic,
                storage: storage(of: binding.accessorBlock),
                attributes: attributes,
                attributeNames: attributeNames,
                isConditional: isConditional,
            )
        }
    }

    private static func storage(of block: AccessorBlockSyntax?) -> MemberStorage {
        guard let block else { return .stored }

        switch block.accessors {
        case .getter:
            return .computed

        case let .accessors(list):
            let observerOnly = !list.isEmpty && list.allSatisfy { accessor in
                switch accessor.accessorSpecifier.tokenKind {
                case .keyword(.didSet), .keyword(.willSet):
                    true

                default:
                    false
                }
            }
            return observerOnly ? .observed : .computed
        }
    }
}

enum NominalKind: Equatable {
    case `struct`
    case `class`
    case `enum`
    case actor
    case other

    var isClass: Bool { self == .class }
    var isStruct: Bool { self == .struct }
    var isEnum: Bool { self == .enum }
}

struct TypeDeclaration {
    let kind: NominalKind
    let name: String
}

extension DeclSyntax {
    var typeDeclaration: TypeDeclaration? {
        if let declaration = self.as(StructDeclSyntax.self) {
            return TypeDeclaration(kind: .struct, name: declaration.name.text)
        }
        if let declaration = self.as(ClassDeclSyntax.self) {
            return TypeDeclaration(kind: .class, name: declaration.name.text)
        }
        if let declaration = self.as(EnumDeclSyntax.self) {
            return TypeDeclaration(kind: .enum, name: declaration.name.text)
        }
        if let declaration = self.as(ActorDeclSyntax.self) {
            return TypeDeclaration(kind: .actor, name: declaration.name.text)
        }
        if let declaration = self.as(ProtocolDeclSyntax.self) {
            return TypeDeclaration(kind: .other, name: declaration.name.text)
        }
        if let declaration = self.as(TypeAliasDeclSyntax.self) {
            return TypeDeclaration(kind: .other, name: declaration.name.text)
        }
        if let declaration = self.as(AssociatedTypeDeclSyntax.self) {
            return TypeDeclaration(kind: .other, name: declaration.name.text)
        }
        return nil
    }
}

struct DeclarationFacts {
    let access: AccessLevel
    let kind: NominalKind
    let typeName: String?
    let isFinal: Bool
    let hasMainActor: Bool
    let inherited: Set<String>
    let members: [MemberFacts]
    let enumCases: [String]
    let conditionalCases: [String]
    let nestedEnums: [String: Self]
    let conditionalNestedEnums: Set<String>
    let declaredTypes: Set<String>
    let declaresInitializer: Bool
    let declaredNames: Set<String>

    init(_ node: some DeclGroupSyntax) {
        let declaration = DeclSyntax(node)
        access = AccessLevel(node.modifiers)
        kind = declaration.typeDeclaration?.kind ?? .other
        typeName = declaration.typeDeclaration?.name
        isFinal = node.modifiers.contains { $0.name.tokenKind == .keyword(.final) }
        hasMainActor = node.attributes.facts.contains { $0.name == "MainActor" }
        inherited = Set(
            (node.inheritanceClause?.inheritedTypes ?? []).map {
                TypeShape.lastSegment($0.type.trimmedDescription)
            },
        )

        var members: [MemberFacts] = []
        var enumCases: [String] = []
        var conditionalCases: [String] = []
        var nestedEnums: [String: Self] = [:]
        var conditionalNestedEnums: Set<String> = []
        var declaredFunctions: Set<String> = []
        var declaredTypes: Set<String> = []
        var declaresInitializer = false
        for item in Self.flattened(node.memberBlock.members) {
            let decl = item.decl
            if let variable = decl.as(VariableDeclSyntax.self) {
                members.append(contentsOf: MemberFacts.rows(of: variable, isConditional: item.conditional))
            } else if let enumeration = decl.as(EnumDeclSyntax.self) {
                nestedEnums[enumeration.name.text] = Self(enumeration)
                declaredTypes.insert(enumeration.name.text)
                if item.conditional { conditionalNestedEnums.insert(enumeration.name.text) }
            } else if let caseDecl = decl.as(EnumCaseDeclSyntax.self) {
                let names = caseDecl.elements.map(\.name.text)
                enumCases.append(contentsOf: names)
                if item.conditional { conditionalCases.append(contentsOf: names) }
            } else if let function = decl.as(FunctionDeclSyntax.self) {
                declaredFunctions.insert(function.name.text)
            } else if let name = decl.typeDeclaration?.name {
                declaredTypes.insert(name)
            } else if decl.is(InitializerDeclSyntax.self) {
                declaresInitializer = true
            }
        }

        self.members = members
        self.enumCases = enumCases
        self.conditionalCases = conditionalCases
        self.nestedEnums = nestedEnums
        self.conditionalNestedEnums = conditionalNestedEnums
        self.declaredTypes = declaredTypes
        self.declaresInitializer = declaresInitializer
        declaredNames = Set(members.compactMap(\.name))
            .union(declaredFunctions)
            .union(declaredTypes)
            .union(declaresInitializer ? ["init"] : [])
    }

    var isPreferenceDomain: Bool { kind.isClass && isFinal && hasMainActor }
    var inheritsObservation: Bool { inherited.contains("Observable") }

    func requireIdentifiers() throws(Contract) {
        for member in members where member.name == nil {
            throw Contract("`\(member.pattern.text)` is not a name.")
        }
    }

    private static func flattened(
        _ items: MemberBlockItemListSyntax,
    ) -> [(decl: DeclSyntax, conditional: Bool)] {
        items.flatMap { item -> [(decl: DeclSyntax, conditional: Bool)] in
            guard let condition = item.decl.as(IfConfigDeclSyntax.self) else {
                return [(item.decl, false)]
            }

            return condition.clauses.flatMap { clause -> [(decl: DeclSyntax, conditional: Bool)] in
                guard case let .decls(nested) = clause.elements else { return [] }

                return flattened(nested).map { ($0.decl, true) }
            }
        }
    }
}

enum InitializerPolicy {
    case client
    case memberwise
}

struct InitializerPlan {
    let parameters: [String]
    let assignments: [String]
    let access: AccessLevel

    init(_ declaration: DeclarationFacts, policy: InitializerPolicy, access: AccessLevel = .public) throws(Contract) {
        try declaration.requireIdentifiers()
        var parameters: [String] = []
        var assignments: [String] = []
        for member in declaration.members where member.isStored && !member.ownsInvalidation {
            try member.requireUnconditional()
            guard let name = member.name, let type = member.type else {
                let name = member.name ?? member.pattern.text
                throw policy == .client
                    ? Contract("`\(name)` must be a stored @Sendable closure var.")
                    : Contract("`\(name)` needs an explicit type annotation.")
            }

            if policy == .client {
                guard !member.isLet else { throw Contract("`\(name)` must be var, not let.") }
                guard member.shape.isSendableClosure else { throw Contract("`\(name)` must be a stored @Sendable closure var.") }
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
            throw policy == .client
                ? Contract("Client requires at least one @Sendable closure var.")
                : Contract("MemberwiseInit requires at least one stored property.")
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

struct TransitionRow {
    let phase: String
    let event: String
    let next: String
}

func transitionRow(of expression: ExprSyntax) -> TransitionRow? {
    guard let call = expression.as(FunctionCallExprSyntax.self), call.arguments.count == 3 else { return nil }

    func part(_ label: String) -> String? {
        call.arguments.first { $0.label?.text == label }?.expression.trimmedDescription
    }
    guard let phase = part("phase"), let event = part("event"), let next = part("next") else { return nil }

    return TransitionRow(phase: phase, event: event, next: next)
}

struct ObservedKey {
    let reference: String
    let keyPaths: [String]
}

func observedKeys(_ persisted: [PersistedProperty]) -> [ObservedKey] {
    var groups = Groups<PersistedProperty>()
    for member in persisted {
        groups.add(member, to: member.keyReference)
    }
    return groups.rows.map { ObservedKey(reference: $0.key, keyPaths: $0.values.map(\.keyPath)) }
}

func observationTable(_ className: String, _ keys: [ObservedKey]) -> String {
    let rows = keys.map { key in
        let mutations = key.keyPaths.lazy.map { "$0.withMutation(keyPath: \($0)) {}" }.joined(separator: " ")
        return "(\(key.reference).name, { \(mutations) })"
    }
    let body = rows.isEmpty
        ? "[]"
        : "[\n\(rows.lazy.map { "        \($0)," }.joined(separator: "\n"))\n    ]"
    return """
    internal static var _generatedObservations: [(key: String, invalidate: (\(className)) -> Void)] {
        \(body)
    }
    """
}

func invalidation(_ keys: [ObservedKey]) -> String {
    var lines = [
        "internal func _invalidate(_ keyName: String) -> Bool {",
        "    switch keyName {",
    ]
    for key in keys {
        lines.append("    case \(key.reference).name:")
        for keyPath in key.keyPaths {
            lines.append("        withMutation(keyPath: \(keyPath)) {}")
        }
        lines.append("        return true")
    }
    lines.append(contentsOf: ["    default:", "        return false", "    }", "}"])
    return lines.joined(separator: "\n")
}

func equalityDeclaration(_ names: [String], access: String) -> String {
    guard !names.isEmpty else { return "\(access)static func == (_: Self, _: Self) -> Bool {\n    true\n}" }

    let comparisons = names.lazy.map { "lhs.\($0) == rhs.\($0)" }.joined(separator: "\n        && ")
    return "\(access)static func == (lhs: Self, rhs: Self) -> Bool {\n    \(comparisons)\n}"
}

func hashingDeclaration(_ names: [String], access: String) -> String {
    guard !names.isEmpty else { return "\(access)func hash(into _: inout Hasher) {}" }

    let combinations = names.lazy.map { "hasher.combine(\($0))" }.joined(separator: "\n    ")
    return "\(access)func hash(into hasher: inout Hasher) {\n    \(combinations)\n}"
}
