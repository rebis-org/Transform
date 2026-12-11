extension ModsLimitDescriptor {
    func clamped(_ value: Int) -> Int { min(max(value, minimum), maximum) }
}

extension ModsCapabilityDescriptor {
    public var methods: [ModsMethodID] { ModsABI.methods(for: id) }
}

extension ModsCapabilityID {
    public var name: String { ModsABI.capability(self).name }

    public init?(name: String) {
        guard let id = ModsABI.capability(named: name) else { return nil }

        self = id
    }
}

extension ModsMethodID {
    public var capability: ModsCapabilityID { ModsABI.method(self).capability }
}

extension ModsLimitID {
    public var key: String { ModsABI.limit(self).key }

    public init?(key: String) {
        guard let id = ModsABI.limit(key: key) else { return nil }

        self = id
    }
}

public enum ModsControl: String, CaseIterable, Sendable {
    case ping = "ping"
    case shutdown = "shutdown"
    case hello = "hello"
    case load = "load"

    public static let capability = "control"
}

public enum ModsFrontend: String, CaseIterable, Sendable, Equatable {
    case javaScript = "js"
    case wasm = "wasm"

    public var entryExtension: String { rawValue }

    public var entryLimit: ModsLimitID {
        switch self {
        case .javaScript:
            .sourceBytes

        case .wasm:
            .moduleBytes
        }
    }
}

extension ModsABI {
    public static let capabilityByID = Dictionary(uniqueKeysWithValues: capabilities.map { ($0.id, $0) })
    public static let methodByID = Dictionary(uniqueKeysWithValues: methods.map { ($0.id, $0) })
    public static let limitByID = Dictionary(uniqueKeysWithValues: limits.map { ($0.id, $0) })
    public static let capabilityByName = Dictionary(uniqueKeysWithValues: capabilities.map { ($0.name, $0.id) })
    public static let limitByKey = Dictionary(uniqueKeysWithValues: limits.map { ($0.key, $0.id) })

    public static let methodsByCapability = Dictionary(grouping: methods, by: \.capability)
        .mapValues { $0.map(\.id) }

    public static let methodByQualifiedName = Dictionary(
        uniqueKeysWithValues: methods.map { method in
            (capability(method.capability).name + "." + method.name, method.id)
        },
    )

    public static let active = capabilities.filter { !$0.isReserved }.map(\.id)
    public static let reserved = capabilities.filter(\.isReserved).map(\.id)

    public static func capability(_ id: ModsCapabilityID) -> ModsCapabilityDescriptor {
        guard let descriptor = capabilityByID[id] else {
            preconditionFailure("The generated capability catalog omits \(id).")
        }

        return descriptor
    }

    public static func method(_ id: ModsMethodID) -> ModsMethodDescriptor {
        guard let descriptor = methodByID[id] else {
            preconditionFailure("The generated method catalog omits \(id).")
        }

        return descriptor
    }

    public static func limit(_ id: ModsLimitID) -> ModsLimitDescriptor {
        guard let descriptor = limitByID[id] else {
            preconditionFailure("The generated limit catalog omits \(id).")
        }

        return descriptor
    }

    public static func capability(named name: String) -> ModsCapabilityID? { capabilityByName[name] }

    public static func limit(key: String) -> ModsLimitID? { limitByKey[key] }

    public static func methods(for capability: ModsCapabilityID) -> [ModsMethodID] {
        methodsByCapability[capability] ?? []
    }

    public static func method(named qualified: String) -> ModsMethodID? { methodByQualifiedName[qualified] }
}
