public import SwiftSyntax
public import SwiftSyntaxMacros
import SwiftCompilerPlugin
import SwiftSyntaxBuilder

public struct PreferenceKeysMacro: MemberMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        guard let prefix = try? AttributeArguments(node).string("namePrefix") else {
            throw Contract("PreferenceKeys requires a namePrefix string literal.")
        }

        let facts = DeclarationFacts(declaration)
        try facts.requireIdentifiers()
        let catalog = KeyCatalog(facts)
        try catalog.requireUnconditional()
        for violation in catalog.violations {
            violation.contract.diagnose(at: violation.node, in: context)
        }

        let access = catalog.access.modifier(forStatic: true)
        var planned: [GeneratedDeclaration] = []
        for key in catalog.rows {
            if let stored = key.storedType {
                planned.append(GeneratedDeclaration(
                    key.reference,
                    """
                    static let \(key.reference) = PreferenceKey<\(stored)>(
                        name: \(Emit.stringLiteral(prefix + key.name)), default: \(key.name),
                    )
                    """,
                ))
            }
            planned.append(GeneratedDeclaration(
                key.nameConstant,
                "\(access)static let \(key.nameConstant): String = \(key.reference).name",
            ))
        }
        planned.append(GeneratedDeclaration(
            "allKeys",
            "static let allKeys: [any SharedPreferenceKey] = [\(catalog.references.joined(separator: ", "))]",
        ))
        for group in catalog.groups {
            let names = group.names.lazy.map { KeyName.constant($0) }.joined(separator: ", ")
            planned.append(GeneratedDeclaration(
                "\(group.name)KeyNames",
                "\(access)static let \(group.name)KeyNames: [String] = [\(names)]",
            ))
        }
        planned.append(GeneratedDeclaration(
            "excludedKeyNames",
            "\(access)static let excludedKeyNames: [String] = [\(catalog.excludedNames.joined(separator: ", "))]",
        ))
        planned.append(GeneratedDeclaration(
            "observedKeyNames",
            "\(access)static let observedKeyNames: [String] = [\(catalog.observedNames.joined(separator: ", "))]",
        ))
        return try Emit.resolve(planned, declared: facts.declaredNames)
    }
}

public struct PreferenceDomainMacro: MemberMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let generatesProjection = try AttributeArguments(node).bool("projection")
        let facts = DeclarationFacts(declaration)
        try facts.requireIdentifiers()
        guard let keyEnum = facts.nestedEnums["Key"] else { throw Contract("PreferenceDomain requires a nested Key enum.") }

        if facts.conditionalNestedEnums.contains("Key") { throw Contract("`Key` is inside a #if clause.") }

        let catalog = KeyCatalog(keyEnum)
        try catalog.requireUnconditional()
        let keys = catalog.projected
        let instanceMembers = Set(facts.members.filter { !$0.isStatic }.compactMap(\.name))
        for member in facts.members where member.isConditional && !member.isStatic {
            guard let name = member.name, keys.contains(where: { $0.name == name }) else { continue }

            throw Contract("`\(name)` is inside a #if clause.")
        }

        var planned: [GeneratedDeclaration] = []
        var propertyNames: Set<String> = []
        for key in keys where !instanceMembers.contains(key.name) {
            propertyNames.insert(key.name)
            planned.append(GeneratedDeclaration(
                key.name,
                "public var \(key.name) = Key.\(key.reference).defaultValue",
            ))
        }

        let rows = keys
            .filter { instanceMembers.contains($0.name) || propertyNames.contains($0.name) }
            .map { ".init(\($0.keyPath), Key.\($0.reference))" }
        if !rows.isEmpty {
            planned.append(GeneratedDeclaration(
                "sync",
                """
                package static var sync: [PreferenceSync<Self>] { [
                    \(rows.joined(separator: ",\n    "))
                ] }
                """,
            ))
        }

        if generatesProjection {
            guard facts.kind.isStruct, let domain = facts.typeName else {
                throw Contract("PreferenceDomain(projection:) applies to a struct.")
            }

            var fields: [String] = []
            for key in keys {
                guard let valueType = key.valueType else {
                    throw Contract("PreferenceDomain cannot read the type of `\(key.name)`.")
                }

                let storage = key.isSynthesized ? "" : "@StorageKey(Key.\(key.reference)) "
                fields.append("\(storage)public var \(key.name): \(valueType) = Key.\(key.reference).defaultValue")
            }
            planned.append(GeneratedDeclaration(
                "Projection",
                """
                @ObservablePreferenceDomain
                @MainActor
                public final class Projection: PreferenceProjection {
                    \(fields.joined(separator: "\n    "))

                    public var value: \(domain) {
                        \(domain)(storage: preferenceStores.standard)
                    }
                }
                """,
            ))
        }
        let declaredSync = Set(facts.members.filter { $0.isStatic && $0.name == "sync" }.compactMap(\.name))
        return try Emit.resolve(planned, declared: instanceMembers.union(declaredSync).union(facts.declaredTypes))
    }
}

public struct ObservablePreferenceDomainMacro {}
extension ObservablePreferenceDomainMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let facts = DeclarationFacts(declaration)
        try facts.requireIdentifiers()
        guard facts.isPreferenceDomain else {
            guard facts.kind.isClass else { throw Contract("`@ObservablePreferenceDomain` applies to a class.") }
            guard facts.isFinal else { throw Contract("`@ObservablePreferenceDomain` requires a final class.") }

            throw Contract("`@ObservablePreferenceDomain` requires a @MainActor class.")
        }
        guard let className = facts.typeName else { throw Contract("`@ObservablePreferenceDomain` applies to a class.") }

        let persisted = facts.persisted
        if let conditional = persisted.first(where: \.isConditional)?.name {
            throw Contract("`\(conditional)` is inside a #if clause.")
        }
        let observed = observedKeys(persisted)
        guard facts.declaresInitializer || !facts.declaredNames.contains("preferenceStores") else {
            throw Contract("`preferenceStores` needs an initializer assigning it.")
        }

        var planned: [GeneratedDeclaration] = [
            GeneratedDeclaration("preferenceStores", "@ObservationIgnored var preferenceStores: PreferenceStores = .live"),
            GeneratedDeclaration(
                "_$observationRegistrar",
                "internal let _$observationRegistrar = Observation.ObservationRegistrar()",
                required: true,
            ),
            GeneratedDeclaration(
                "access",
                """
                internal nonisolated func access<Member>(keyPath: KeyPath<\(className), Member>) {
                    _$observationRegistrar.access(self, keyPath: keyPath)
                }
                """,
                required: true,
            ),
            GeneratedDeclaration(
                "withMutation",
                """
                internal nonisolated func withMutation<Member, Result>(keyPath: KeyPath<\(className), Member>, _ mutation: () throws -> Result) rethrows -> Result {
                    try _$observationRegistrar.withMutation(of: self, keyPath: keyPath, mutation)
                }
                """,
                required: true,
            ),
            GeneratedDeclaration("_generatedObservations", observationTable(className, observed), required: true),
            GeneratedDeclaration(
                "_generatedObservedKeyNames",
                """
                internal static var _generatedObservedKeyNames: [String] {
                    _generatedObservations.map { $0.key }
                }
                """,
                required: true,
            ),
            GeneratedDeclaration("_invalidate", invalidation(observed), required: true),
            GeneratedDeclaration(
                "invalidate",
                """
                @discardableResult
                public func invalidate(_ keyName: String) -> Bool { _invalidate(keyName) }
                """,
            ),
            GeneratedDeclaration(
                "invalidateAll",
                """
                public func invalidateAll() { for row in Self._generatedObservations { row.invalidate(self) } }
                """,
            ),
        ]
        if !facts.declaresInitializer {
            planned.append(GeneratedDeclaration("monitors", "internal var monitors: [ExternalChangeMonitor] = []"))
            planned.append(GeneratedDeclaration(
                "init",
                """
                package init(storage: PreferenceStorage, ignoreExternalChanges: Bool = false) {
                    preferenceStores = PreferenceStores(standard: storage, shared: storage)
                    if !ignoreExternalChanges {
                        monitors = [ExternalChangeMonitor(storage: storage, keys: Self._generatedObservedKeyNames) {
                            [weak self] names in
                            guard let self else { return }
                            for name in names { _ = _invalidate(name) }
                        }]
                    }
                }
                """,
            ))
        }
        return try Emit.resolve(planned, declared: facts.declaredNames)
    }
}

extension ObservablePreferenceDomainMacro: MemberAttributeMacro {
    public static func expansion(
        of _: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext,
    ) -> [AttributeSyntax] {
        let facts = DeclarationFacts(declaration)
        guard facts.isPreferenceDomain,
              let variable = member.as(VariableDeclSyntax.self),
              let binding = MemberFacts.rows(of: variable).first,
              let name = binding.name,
              binding.isPlainStored, !binding.isLet, !binding.has("ObservationIgnored"),
              variable.bindings.count == 1, !binding.has("PreferenceObserved"),
              !facts.members.contains(where: { $0.isConditional && $0.name == name })
        else { return [] }
        guard binding.type != nil else {
            let name = variable.bindings.first?.pattern.trimmedDescription ?? "property"
            Contract("`\(name)` needs an explicit type annotation.").diagnose(at: variable, in: context)
            return []
        }

        return ["@PreferenceObserved"]
    }
}

extension ObservablePreferenceDomainMacro: ExtensionMacro {
    public static func expansion(
        of _: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) -> [ExtensionDeclSyntax] {
        let facts = DeclarationFacts(declaration)
        guard facts.isPreferenceDomain, !facts.inheritsObservation else { return [] }

        let conformance: DeclSyntax = "extension \(type.trimmed): Observable {}"
        return conformance.as(ExtensionDeclSyntax.self).map { [$0] } ?? []
    }
}

public struct PreferenceObservedMacro: AccessorMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in _: some MacroExpansionContext,
    ) -> [AccessorDeclSyntax] {
        guard let variable = declaration.as(VariableDeclSyntax.self),
              let persisted = MemberFacts.rows(of: variable).first.flatMap(PersistedProperty.init)
        else { return [] }

        return [
            """
            get {
                access(keyPath: \(raw: persisted.keyPath))
                return \(raw: persisted.keyReference).value(in: preferenceStores.standard)
            }
            """,
            """
            set {
                if \(raw: persisted.keyReference).update(newValue, in: preferenceStores.standard) {
                    withMutation(keyPath: \(raw: persisted.keyPath)) {}
                }
            }
            """,
        ]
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
            throw Contract("`\(name)` is not a valid access level.")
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
        guard facts.kind.isStruct || facts.kind.isClass else { throw Contract("MemberwiseEquatable applies to a struct or a class.") }
        guard facts.inherited.contains("Equatable") || facts.inherited.contains("Hashable") else {
            throw Contract("MemberwiseEquatable requires Equatable or Hashable.")
        }

        var compared: [String] = []
        for member in facts.members where member.isStored {
            try member.requireUnconditional()
            guard let name = member.name, !member.ownsInvalidation, !member.has("EqualityExcluded") else { continue }
            guard !member.shape.isClosure else {
                Contract("`\(name)` is a closure; add @EqualityExcluded.").diagnose(
                    at: member.node,
                    in: context,
                    fixIts: [exclusionFixIt(for: member.node)],
                )
                continue
            }

            compared.append(name)
        }

        let staticAccess = facts.access.requirementModifier(forStatic: true)
        var planned = [GeneratedDeclaration("==", equalityDeclaration(compared, access: staticAccess))]
        if facts.inherited.contains("Hashable") {
            planned.append(GeneratedDeclaration(
                "hash",
                hashingDeclaration(compared, access: facts.access.requirementModifier(forStatic: false)),
            ))
        }
        return try Emit.resolve(planned, declared: facts.declaredNames)
    }
}

public struct CaseIdentifiableMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let facts = DeclarationFacts(declaration)
        guard facts.kind.isEnum else { throw Contract("CaseIdentifiable applies to an enum.") }
        guard facts.inherited.contains("Identifiable") else { throw Contract("CaseIdentifiable requires Identifiable conformance.") }

        if let conditional = facts.conditionalCases.first {
            throw Contract("`\(conditional)` is inside a #if clause.")
        }
        guard !facts.enumCases.isEmpty else { throw Contract("CaseIdentifiable requires at least one enum case.") }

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
        guard types.count == 2 else { throw Contract("TransitionTable requires <Phase, Event> type arguments.") }

        let facts = DeclarationFacts(declaration)
        guard let rows = facts.members.first(where: { $0.name == "rows" }) else {
            throw Contract("TransitionTable requires a `static let rows` array literal.")
        }

        try rows.requireUnconditional()
        guard let elements = rows.initializer?.as(ArrayExprSyntax.self)?.elements, !elements.isEmpty else {
            throw Contract("TransitionTable requires a `static let rows` array literal.")
        }

        var groups = Groups<String>()
        var seen: Set<String> = []
        for element in elements {
            guard let row = transitionRow(of: element.expression) else { throw Contract("Rows must be `.init(phase:event:next:)` with literal references.") }
            guard seen.insert("\(row.phase)|\(row.event)").inserted else {
                Contract("duplicate (phase, event) row").diagnose(at: element.expression, in: context)
                continue
            }

            groups.add("\(row.event): \(row.next)", to: row.phase)
        }

        let entries = groups.rows.map { "\($0.key): [\($0.values.joined(separator: ", "))]" }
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

public struct ModsWireMacro: MemberMacro {
    public static func expansion(
        of _: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo _: [TypeSyntax],
        in _: some MacroExpansionContext,
    ) throws(Contract) -> [DeclSyntax] {
        let facts = DeclarationFacts(declaration)
        guard facts.kind.isStruct else { throw Contract("ModsWire applies to a struct.") }

        try facts.requireIdentifiers()
        let stored = facts.members.filter(\.isPlainStored)
        guard !stored.isEmpty else { throw Contract("ModsWire requires at least one stored property.") }

        let fields = try stored.map(ModsWireField.init)
        var keys: Set<String> = []
        for field in fields {
            guard keys.insert(field.key).inserted else { throw Contract("duplicate wire key `\(field.key)`.") }
        }

        let access = facts.access.modifier
        return [
            Emit.declaration(fields.initializerSource(access: access)),
            Emit.declaration(fields.treeSource(access: access)),
        ]
    }
}

private struct ModsWireField {
    enum Kind {
        case scalar(String)
        case optionalScalar(String, isJSON: Bool)
        case array(String)
        case dictionary
    }

    let name: String
    let key: String
    let kind: Kind
    let optional: Bool
    let lenient: Bool
    let defaultValue: String?

    init(_ member: MemberFacts) throws(Contract) {
        guard let name = member.name, let type = member.type else {
            throw Contract("`\(member.name ?? member.pattern.text)` needs an explicit type annotation.")
        }
        guard !member.isLet else { throw Contract("`\(name)` must be var for ModsWire.") }

        try member.requireUnconditional()

        let key = member.attribute("Wire")?.literal() ?? name
        let markedOptional = member.has("WireOptional")
        let lenient = member.has("WireLenient")
        let (base, isOptionalType) = Self.unwrap(type)
        let optional = isOptionalType || markedOptional
        if lenient, !optional { throw Contract("ModsWire cannot decode the type of `\(name)`.") }

        let kind: Kind
        switch base.as(TypeSyntaxEnum.self) {
        case let .arrayType(array):
            guard !isOptionalType else { throw Contract("ModsWire cannot decode the type of `\(name)`.") }

            kind = .array(array.element.trimmedDescription)

        case let .dictionaryType(dictionary):
            guard !isOptionalType,
                  dictionary.key.trimmedDescription == "String",
                  dictionary.value.trimmedDescription == "Int" else {
                throw Contract("ModsWire cannot decode the type of `\(name)`.")
            }

            kind = .dictionary

        default:
            let text = base.trimmedDescription
            guard !text.isEmpty, !TypeShape(base).isOptional else {
                throw Contract("ModsWire cannot decode the type of `\(name)`.")
            }

            kind = isOptionalType ? .optionalScalar(text, isJSON: text == "ModsJSON") : .scalar(text)
        }

        let defaultExpression: String?
        switch kind {
        case .optionalScalar:
            defaultExpression = "nil"

        case .array:
            defaultExpression = member.initializer?.trimmedDescription ?? "[]"

        case .dictionary:
            defaultExpression = member.initializer?.trimmedDescription ?? "[:]"

        case .scalar:
            if markedOptional {
                guard let initializer = member.initializer?.trimmedDescription else {
                    throw Contract("`\(name)` needs a default value for ModsWire.")
                }

                defaultExpression = initializer
            } else {
                defaultExpression = nil
            }
        }

        self.name = name
        self.key = key
        self.kind = kind
        self.optional = optional
        self.lenient = lenient
        defaultValue = defaultExpression
    }

    private static func unwrap(_ type: TypeSyntax) -> (TypeSyntax, Bool) {
        switch type.as(TypeSyntaxEnum.self) {
        case let .optionalType(optional):
            return (optional.wrappedType, true)

        case let .implicitlyUnwrappedOptionalType(optional):
            return (optional.wrappedType, true)

        case let .identifierType(identifier) where identifier.name.text == "Optional":
            if let argument = identifier.genericArgumentClause?.arguments.first?.argument,
               case let .type(wrapped) = argument {
                return (wrapped, true)
            }

        default:
            break
        }
        return (type, false)
    }
}

extension [ModsWireField] {
    func initializerSource(access: String) -> String {
        var lines = [
            "\(access)init?(_ tree: ModsJSON) {",
            "    guard case let .object(object) = tree else { return nil }",
        ]
        for field in self {
            lines.append(contentsOf: field.decodeLines)
        }
        let arguments = map { "\($0.name): \($0.name)" }.joined(separator: ", ")
        lines.append("    var wireValue = Self(\(arguments))")
        lines.append("    guard Self.validate(&wireValue) else { return nil }")
        lines.append("    self = wireValue")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    func treeSource(access: String) -> String {
        var lines = [
            "\(access)var tree: ModsJSON {",
            "    var fields: [String: ModsJSON] = [:]",
            "    fields.reserveCapacity(\(count))",
        ]
        for field in self {
            lines.append(contentsOf: field.treeLines)
        }
        lines.append("    return .object(fields)")
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}

extension ModsWireField {
    var decodeLines: [String] {
        switch kind {
        case let .scalar(type):
            guard optional else {
                return ["    guard let \(name) = object[\(Emit.stringLiteral(key))].flatMap({ \(type).decode($0) }) else { return nil }"]
            }

            var lines = ["    var \(name): \(type) = \(defaultValue ?? "nil")"]
            lines.append("    if let raw = object[\(Emit.stringLiteral(key))] {")
            if lenient {
                lines.append("        if let decoded = \(type).decode(raw) { \(name) = decoded }")
            } else {
                lines.append("        guard let decoded = \(type).decode(raw) else { return nil }")
                lines.append("        \(name) = decoded")
            }
            lines.append("    }")
            return lines

        case let .optionalScalar(type, _):
            var lines = ["    var \(name): \(type)? = nil"]
            lines.append("    if let raw = object[\(Emit.stringLiteral(key))] {")
            if lenient {
                lines.append("        if let decoded = \(type).decode(raw) { \(name) = decoded }")
            } else {
                lines.append("        guard let decoded = \(type).decode(raw) else { return nil }")
                lines.append("        \(name) = decoded")
            }
            lines.append("    }")
            return lines

        case let .array(element):
            var lines = ["    var \(name): [\(element)] = \(defaultValue ?? "[]")"]
            lines.append("    if let raw = object[\(Emit.stringLiteral(key))] {")
            lines.append("        guard let values = raw.arrayValue else { return nil }")
            lines.append("        var decoded: [\(element)] = []")
            lines.append("        decoded.reserveCapacity(values.count)")
            lines.append("        for value in values {")
            lines.append("            guard let item = \(element).decode(value) else { return nil }")
            lines.append("            decoded.append(item)")
            lines.append("        }")
            lines.append("        \(name) = decoded")
            lines.append("    }")
            return lines

        case .dictionary:
            var lines = ["    var \(name): [String: Int] = \(defaultValue ?? "[:]")"]
            lines.append("    if let raw = object[\(Emit.stringLiteral(key))] {")
            lines.append("        guard let values = raw.objectValue else { return nil }")
            lines.append("        var decoded: [String: Int] = [:]")
            lines.append("        decoded.reserveCapacity(values.count)")
            lines.append("        for (key, value) in values {")
            lines.append("            guard let integer = value.integerValue else { continue }")
            lines.append("            decoded[key] = Int(clamping: integer)")
            lines.append("        }")
            lines.append("        \(name) = decoded")
            lines.append("    }")
            return lines
        }
    }

    var treeLines: [String] {
        switch kind {
        case .scalar:
            ["    fields[\(Emit.stringLiteral(key))] = \(name).tree"]

        case let .optionalScalar(_, isJSON):
            ["    if let \(name) { fields[\(Emit.stringLiteral(key))] = \(name)\(isJSON ? "" : ".tree") }"]

        case .array:
            ["    fields[\(Emit.stringLiteral(key))] = .array(\(name).map(\\.tree))"]

        case .dictionary:
            ["    fields[\(Emit.stringLiteral(key))] = .object(\(name).mapValues { .integer(Int64($0)) })"]
        }
    }
}

@main
struct MacroPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [
        PreferenceKeysMacro.self,
        PreferenceDomainMacro.self,
        ClientMacro.self,
        MemberwiseInitMacro.self,
        MemberwiseEquatableMacro.self,
        MarkerMacro.self,
        CaseIdentifiableMacro.self,
        TransitionTableMacro.self,
        ObservablePreferenceDomainMacro.self,
        PreferenceObservedMacro.self,
        LocalizedMacro.self,
        ModsWireMacro.self,
    ]
}
