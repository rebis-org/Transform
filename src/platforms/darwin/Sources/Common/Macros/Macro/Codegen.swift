import SwiftSyntax
import SwiftSyntaxBuilder

enum Substitution: Int {
    case zero = 0
    case one = 1
    case two = 2
}

struct LocalizedKeyTable {
    private let arities: [String: Substitution]
    private let byLength: [Int: [String]]

    init(zero: [String], one: [String], two: [String]) {
        let rows = [(zero, Substitution.zero), (one, .one), (two, .two)]
            .flatMap { keys, substitution in keys.map { ($0, substitution) } }
        arities = Dictionary(uniqueKeysWithValues: rows)
        byLength = Dictionary(grouping: arities.keys) { $0.unicodeScalars.count }
            .mapValues { $0.sorted() }
    }

    func substitution(of key: String) -> Substitution? { arities[key] }

    func nearest(to key: String) -> String? {
        let length = key.unicodeScalars.count
        let limit = min(2, max(1, length / 6))
        var best: (candidate: String, distance: Int)?
        for candidateLength in length - limit ... length + limit {
            for candidate in byLength[candidateLength] ?? [] {
                let distance = editDistance(key, candidate)
                guard distance <= limit else { continue }

                if distance < (best?.distance ?? .max) {
                    best = (candidate, distance)
                }
            }
        }
        return best?.candidate
    }

    private func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs.unicodeScalars)
        let right = Array(rhs.unicodeScalars)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0 ... right.count)
        for row in 1 ... left.count {
            var current = [row] + Array(repeating: 0, count: right.count)
            for column in 1 ... right.count {
                let substitution = previous[column - 1] + (left[row - 1] == right[column - 1] ? 0 : 1)
                current[column] = min(previous[column] + 1, current[column - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[right.count]
    }
}

struct Groups<Value> {
    private var order: [String] = []
    private var buckets: [String: [Value]] = [:]

    mutating func add(_ value: Value, to key: String) {
        guard buckets[key] != nil else {
            order.append(key)
            buckets[key] = [value]
            return
        }

        buckets[key]?.append(value)
    }

    var rows: [(key: String, values: [Value])] {
        order.map { ($0, buckets[$0] ?? []) }
    }
}

enum KeyName {
    static func key(_ name: String) -> String { name + "Key" }
    static func constant(_ name: String) -> String { name + "Name" }
    static func path(_ name: String) -> String { "\\.\(name)" }
}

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

    var reference: String { if isSynthesized { KeyName.key(name) } else { name } }
    var nameConstant: String { KeyName.constant(name) }
    var keyPath: String { KeyName.path(name) }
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
                    contract: Contract("`\(member.pattern.text)` is not a name."),
                ))
                continue
            }

            if let attribute = member.attribute("PreferenceGroup") {
                if let group = attribute.literal() {
                    pendingGroups.append(PendingGroup(name: name, group: group, node: member.node))
                } else {
                    violations.append(KeyViolation(
                        node: member.node,
                        contract: Contract("A string literal is required for `PreferenceGroup`."),
                    ))
                }
            }

            guard !Self.isReserved(name), let row = Self.row(of: member, name: name) else { continue }

            rows.append(row)
        }
        self.rows = rows

        let names = Set(rows.map(\.name))
        var grouped = Groups<String>()
        for pending in pendingGroups {
            guard names.contains(pending.name) else {
                violations.append(KeyViolation(
                    node: pending.node,
                    contract: Contract("`\(pending.name)` has group `\(pending.group)` but is not a key."),
                ))
                continue
            }
            guard Self.isLowerCamelCase(pending.group) else {
                violations.append(KeyViolation(
                    node: pending.node,
                    contract: Contract("group name `\(pending.group)` must be lowerCamelCase."),
                ))
                continue
            }

            grouped.add(pending.name, to: pending.group)
        }
        groups = grouped.rows.map { GroupRow(name: $0.key, names: $0.values) }
        self.violations = violations
    }

    private static func isLowerCamelCase(_ text: String) -> Bool {
        text.wholeMatch(of: #/[a-z][A-Za-z0-9]*/#) != nil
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

    func requireUnconditional() throws(Contract) {
        guard let name = rows.first(where: \.isConditional)?.name else { return }

        throw Contract("`\(name)` is inside a #if clause.")
    }

    var projected: [KeyRow] { rows.filter { !$0.excluded } }
    var observedNames: [String] { projected.map(\.nameConstant) }
    var excludedNames: [String] { rows.filter(\.excluded).map(\.nameConstant) }
    var references: [String] { rows.map(\.reference) }
}

struct PersistedProperty {
    let name: String
    let keyReference: String
    let isConditional: Bool

    var keyPath: String { KeyName.path(name) }

    init?(_ member: MemberFacts) {
        guard let name = member.name, member.isPlainStored, !member.isLet,
              !member.has("ObservationIgnored"), member.type != nil,
              member.node.bindings.count == 1
        else { return nil }

        self.name = name
        keyReference = member.attribute("StorageKey")?.arguments.first?.trimmedDescription
            ?? "Key." + KeyName.key(name)
        isConditional = member.isConditional
    }
}

extension DeclarationFacts {
    var persisted: [PersistedProperty] { members.compactMap(PersistedProperty.init) }
}

struct GeneratedDeclaration {
    let name: String
    let text: String
    let required: Bool

    init(_ name: String, _ text: String, required: Bool = false) {
        self.name = name
        self.text = text
        self.required = required
    }
}

enum Emit {
    static func declaration(_ source: String) -> DeclSyntax { "\(raw: source)" }

    static func stringLiteral(_ value: String) -> String { String(reflecting: value) }

    static func resolve(_ planned: [GeneratedDeclaration], declared: Set<String>) throws(Contract) -> [DeclSyntax] {
        var declarations: [DeclSyntax] = []
        for row in planned {
            if declared.contains(row.name) {
                if row.required { throw Contract("The type already declares `\(row.name)`.") }
                continue
            }

            declarations.append(declaration(row.text))
        }
        return declarations
    }
}
