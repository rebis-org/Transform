import SwiftSyntax

struct KeyRow {
    enum Origin {
        case synthesized(type: String)
        case explicit(valueType: String?)
    }

    let name: String
    let origin: Origin
    let excluded: Bool
    let isConditional: Bool

    var isSynthesized: Bool {
        if case .synthesized = origin { true } else { false }
    }

    var storedType: String? {
        if case let .synthesized(type) = origin { type } else { nil }
    }

    var valueType: String? {
        switch origin {
        case let .synthesized(type):
            type

        case let .explicit(valueType):
            valueType
        }
    }

    var reference: String { if isSynthesized { name + "Key" } else { name } }
    var nameConstant: String { name + "Name" }
    var keyPath: String { "\\.\(name)" }
}

struct KeyViolation {
    let node: VariableDeclSyntax
    let contract: Contract
}

struct GroupRow {
    let name: String
    let names: [String]
}

private struct PendingGroup {
    let name: String
    let group: String
    let node: VariableDeclSyntax
}

struct KeyCatalog {
    let rows: [KeyRow]
    let groups: [GroupRow]
    let violations: [KeyViolation]
    let access: AccessLevel

    init(_ keyEnum: DeclarationFacts) {
        access = keyEnum.access

        var rows: [KeyRow] = []
        var violations: [KeyViolation] = []
        var pendingGroups: [PendingGroup] = []
        for member in keyEnum.members {
            guard let name = member.name else {
                violations.append(KeyViolation(
                    node: member.node,
                    contract: .nonIdentifierPattern(member.pattern.text),
                ))
                continue
            }

            if let attribute = member.attribute("PreferenceGroup") {
                if let group = attribute.literal() {
                    pendingGroups.append(PendingGroup(name: name, group: group, node: member.node))
                } else {
                    violations.append(KeyViolation(
                        node: member.node,
                        contract: .stringArgumentNotLiteral("PreferenceGroup"),
                    ))
                }
            }

            guard !Self.isReserved(name), let row = Self.row(of: member, name: name) else { continue }

            rows.append(row)
        }
        self.rows = rows

        let names = Set(rows.map(\.name))
        var order: [String] = []
        var grouped: [String: [String]] = [:]
        for pending in pendingGroups {
            guard names.contains(pending.name) else {
                violations.append(KeyViolation(
                    node: pending.node,
                    contract: .groupedNonKey(member: pending.name, group: pending.group),
                ))
                continue
            }
            guard Identifier.isLowerCamelCase(pending.group) else {
                violations.append(KeyViolation(
                    node: pending.node,
                    contract: .groupNameShape(pending.group),
                ))
                continue
            }

            if grouped[pending.group] == nil { order.append(pending.group) }
            grouped[pending.group, default: []].append(pending.name)
        }
        groups = order.compactMap { group in grouped[group].map { GroupRow(name: group, names: $0) } }
        self.violations = violations
    }

    private static func isReserved(_ name: String) -> Bool {
        name == "allKeys" || name == "excludedKeyNames" || name == "observedKeyNames"
            || name.hasSuffix("KeyNames")
    }

    private static func row(of member: MemberFacts, name: String) -> KeyRow? {
        let excluded = member.has("PreferenceExcluded")
        let explicit = TypeShape.isPreferenceKey(member.type)
            || (member.type == nil && TypeShape.isPreferenceKeyCall(member.initializer))

        if explicit {
            let description = member.type?.trimmedDescription ?? member.initializer?.trimmedDescription
            return KeyRow(
                name: name,
                origin: .explicit(valueType: TypeShape.genericArgument(in: description)),
                excluded: excluded,
                isConditional: member.isConditional,
            )
        }
        guard let type = member.type, member.initializer != nil else { return nil }

        return KeyRow(
            name: name,
            origin: .synthesized(type: type.trimmedDescription),
            excluded: excluded,
            isConditional: member.isConditional,
        )
    }

    var conditionalNames: [String] { rows.filter(\.isConditional).map(\.name) }
    var projected: [KeyRow] { rows.filter { !$0.excluded } }
    var observedNames: [String] { projected.map(\.nameConstant) }
    var excludedNames: [String] { rows.filter(\.excluded).map(\.nameConstant) }
    var references: [String] { rows.map(\.reference) }
}

struct PersistedProperty {
    let name: String
    let keyReference: String
    let isConditional: Bool

    var keyPath: String { "\\.\(name)" }

    init?(_ member: MemberFacts) {
        guard let name = member.name, member.isPlainStored, !member.isLet,
              !member.has("ObservationIgnored"), member.type != nil,
              member.node.bindings.count == 1
        else { return nil }

        self.name = name
        keyReference = member.attribute("StorageKey")?.arguments.first?.trimmedDescription
            ?? "Key.\(name + "Key")"
        isConditional = member.isConditional
    }
}

extension DeclarationFacts {
    var persisted: [PersistedProperty] { members.compactMap(PersistedProperty.init) }
}
