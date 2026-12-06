import SwiftParser
import SwiftSyntax

enum AccessLevel: String {
    case `private` = "private"
    case `fileprivate` = "fileprivate"
    case `internal` = "internal"
    case package = "package"
    case `public` = "public"
    case open = "open"

    init(_ modifiers: DeclModifierListSyntax) {
        for modifier in modifiers {
            switch modifier.name.tokenKind {
            case .keyword(.open):
                self = .open
                return

            case .keyword(.public):
                self = .public
                return

            case .keyword(.package):
                self = .package
                return

            case .keyword(.fileprivate):
                self = .fileprivate
                return

            case .keyword(.private):
                self = .private
                return

            case .keyword(.internal):
                self = .internal
                return

            default:
                continue
            }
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

enum Identifier {
    static func isValid(_ text: String) -> Bool {
        text.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil
    }

    static func isLowerCamelCase(_ text: String) -> Bool {
        text.wholeMatch(of: #/[a-z][A-Za-z0-9]*/#) != nil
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
                sendable = sendable || attributed.attributes.contains { element in
                    guard case let .attribute(attribute) = element else { return false }

                    return Self.lastSegment(attribute.attributeName.trimmedDescription) == "Sendable"
                }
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

        switch type.as(TypeSyntaxEnum.self) {
        case .identifierType, .memberType:
            return baseName(type) == "PreferenceKey"

        case let .optionalType(optional):
            return isPreferenceKey(optional.wrappedType)

        case let .implicitlyUnwrappedOptionalType(optional):
            return isPreferenceKey(optional.wrappedType)

        case let .attributedType(attributed):
            return isPreferenceKey(attributed.baseType)

        default:
            return false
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
            throw Contract.stringArgumentNotLiteral(label ?? "argument")
        }

        return literal
    }

    func bool(_ label: String) throws(Contract) -> Bool {
        guard let argument = elements.first(where: { $0.label?.text == label }) else {
            guard elements.isEmpty else { throw Contract.unexpectedAttributeArgument(label) }

            return false
        }
        guard let literal = argument.expression.as(BooleanLiteralExprSyntax.self) else {
            throw Contract.boolArgumentNotLiteral(label)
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

private let invalidationOwners: Set<String> = [
    "State", "StateObject", "ObservedObject", "Environment", "EnvironmentObject",
    "FocusState", "GestureState", "Namespace", "ScaledMetric",
]

struct MemberFacts {
    let node: VariableDeclSyntax
    let pattern: Pattern
    let name: String?
    let type: TypeSyntax?
    let shape: TypeShape
    let initializer: ExprSyntax?
    let isLet: Bool
    let isStatic: Bool
    let hasAccessors: Bool
    let hasOnlyObservers: Bool
    let attributes: [AttributeFacts]
    let attributeNames: Set<String>
    let isConditional: Bool

    var hasStorage: Bool { !hasAccessors || hasOnlyObservers }
    var isStored: Bool { !isStatic && hasStorage }
    var isPlainStored: Bool { !isStatic && !hasAccessors }
    var ownsInvalidation: Bool { !attributeNames.isDisjoint(with: invalidationOwners) }

    func has(_ attribute: String) -> Bool { attributeNames.contains(attribute) }
    func attribute(_ named: String) -> AttributeFacts? { attributes.first { $0.name == named } }

    static func rows(of variable: VariableDeclSyntax, isConditional: Bool = false) -> [Self] {
        let isStatic = variable.modifiers.contains { $0.name.tokenKind == .keyword(.static) }
        let isLet = variable.bindingSpecifier.tokenKind == .keyword(.let)
        let attributes = variable.attributes.compactMap { element -> AttributeFacts? in
            guard case let .attribute(attribute) = element else { return nil }

            return AttributeFacts(attribute)
        }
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
                hasAccessors: binding.accessorBlock != nil,
                hasOnlyObservers: binding.accessorBlock.map { Self.isObserverOnly($0.accessors) } ?? false,
                attributes: attributes,
                attributeNames: attributeNames,
                isConditional: isConditional,
            )
        }
    }

    private static func isObserverOnly(_ accessors: AccessorBlockSyntax.Accessors) -> Bool {
        switch accessors {
        case .getter:
            false

        case let .accessors(list):
            !list.isEmpty && list.allSatisfy { accessor in
                switch accessor.accessorSpecifier.tokenKind {
                case .keyword(.didSet), .keyword(.willSet):
                    true

                default:
                    false
                }
            }
        }
    }
}

enum NominalKind: Equatable {
    case `struct`
    case `class`
    case `enum`
    case actor
    case other

    init(_ node: some DeclGroupSyntax) {
        if node.is(StructDeclSyntax.self) {
            self = .struct
        } else if node.is(ClassDeclSyntax.self) {
            self = .class
        } else if node.is(EnumDeclSyntax.self) {
            self = .enum
        } else if node.is(ActorDeclSyntax.self) {
            self = .actor
        } else {
            self = .other
        }
    }

    var isClass: Bool { self == .class }
    var isStruct: Bool { self == .struct }
    var isEnum: Bool { self == .enum }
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
    let declaredFunctions: Set<String>
    let declaredTypes: Set<String>
    let declaresInitializer: Bool
    let declaredNames: Set<String>

    init(_ node: some DeclGroupSyntax) {
        access = AccessLevel(node.modifiers)
        kind = NominalKind(node)
        typeName = Self.name(of: node)
        isFinal = node.modifiers.contains { $0.name.tokenKind == .keyword(.final) }
        hasMainActor = node.attributes.contains { element in
            guard case let .attribute(attribute) = element else { return false }

            return TypeShape.lastSegment(attribute.attributeName.trimmedDescription) == "MainActor"
        }
        inherited = Set(
            (node.inheritanceClause?.inheritedTypes ?? []).compactMap {
                $0.type.trimmedDescription.split(separator: ".").last.map(String.init)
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
            } else if let name = Self.nestedTypeName(decl) {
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
        self.declaredFunctions = declaredFunctions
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
            throw Contract.nonIdentifierPattern(member.pattern.text)
        }
    }

    private static func name(of node: some DeclGroupSyntax) -> String? {
        if let declaration = node.as(ClassDeclSyntax.self) { return declaration.name.text }
        if let declaration = node.as(StructDeclSyntax.self) { return declaration.name.text }
        if let declaration = node.as(EnumDeclSyntax.self) { return declaration.name.text }
        if let declaration = node.as(ActorDeclSyntax.self) { return declaration.name.text }
        if let declaration = node.as(ProtocolDeclSyntax.self) { return declaration.name.text }

        return nil
    }

    private static func nestedTypeName(_ decl: DeclSyntax) -> String? {
        if let declaration = decl.as(StructDeclSyntax.self) { return declaration.name.text }
        if let declaration = decl.as(ClassDeclSyntax.self) { return declaration.name.text }
        if let declaration = decl.as(ActorDeclSyntax.self) { return declaration.name.text }
        if let declaration = decl.as(ProtocolDeclSyntax.self) { return declaration.name.text }
        if let declaration = decl.as(TypeAliasDeclSyntax.self) { return declaration.name.text }
        if let declaration = decl.as(AssociatedTypeDeclSyntax.self) { return declaration.name.text }

        return nil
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
