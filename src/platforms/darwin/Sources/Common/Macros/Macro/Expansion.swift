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
            throw Contract.keysNeedsPrefix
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
        guard let keyEnum = facts.nestedEnums["Key"] else { throw Contract.domainNeedsKeyEnum }

        if facts.conditionalNestedEnums.contains("Key") { throw Contract.conditionalMember("Key") }

        let catalog = KeyCatalog(keyEnum)
        try catalog.requireUnconditional()
        let keys = catalog.projected
        let instanceMembers = Set(facts.members.filter { !$0.isStatic }.compactMap(\.name))
        for member in facts.members where member.isConditional && !member.isStatic {
            guard let name = member.name, keys.contains(where: { $0.name == name }) else { continue }

            throw Contract.conditionalMember(name)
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
                throw Contract.domainProjectionNeedsStruct
            }

            var fields: [String] = []
            for key in keys {
                guard let valueType = key.valueType else {
                    throw Contract.domainUnreadableValueType(key.name)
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
            guard facts.kind.isClass else { throw Contract.observableNeedsClass }
            guard facts.isFinal else { throw Contract.observableNeedsFinal }

            throw Contract.observableNeedsMainActor
        }
        guard let className = facts.typeName else { throw Contract.observableNeedsClass }

        let persisted = facts.persisted
        if let conditional = persisted.first(where: \.isConditional)?.name {
            throw Contract.conditionalMember(conditional)
        }
        let observed = observedKeys(persisted)
        guard facts.declaresInitializer || !facts.declaredNames.contains("preferenceStores") else {
            throw Contract.declaredStoreNeedsInitializer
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
            Contract.observableNeedsTypeAnnotation(name).diagnose(at: variable, in: context)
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
            try member.requireUnconditional()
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

        try rows.requireUnconditional()
        guard let elements = rows.initializer?.as(ArrayExprSyntax.self)?.elements, !elements.isEmpty else {
            throw Contract.transitionNeedsRows
        }

        var groups = Groups<String>()
        var seen: Set<String> = []
        for element in elements {
            guard let row = transitionRow(of: element.expression) else { throw Contract.transitionRowShape }
            guard seen.insert("\(row.phase)|\(row.event)").inserted else {
                Contract.duplicateTransitionRow.diagnose(at: element.expression, in: context)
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
    ]
}
