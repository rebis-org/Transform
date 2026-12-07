import Macros

@MemberwiseInit(access: "private")
public struct ModsLimits: Sendable, Equatable {
    @usableFromInline var values: [Int]

    public static let defaults = Self(values: ModsLimitID.allCases.map { ModsABI.limit($0).initial })

    public static func effective(user: [String: Int], manifest: [String: Int]) -> Self {
        var columns = defaults.values
        for descriptor in ModsABI.limits {
            let chosen = user[descriptor.key] ?? descriptor.initial
            let declared = manifest[descriptor.key] ?? chosen
            let bounded = min(max(min(chosen, declared), descriptor.minimum), descriptor.maximum)
            columns[Int(descriptor.id.rawValue)] = bounded
        }
        return Self(values: columns)
    }

    public static func normalize(_ tree: ModsJSON) -> Self {
        var columns = defaults.values
        for (key, value) in tree.objectValue ?? [:] {
            guard let id = ModsLimitID(key: key), let raw = value.integerValue else { continue }

            let descriptor = ModsABI.limit(id)
            columns[Int(id.rawValue)] = min(max(Int(clamping: raw), descriptor.minimum), descriptor.maximum)
        }
        return Self(values: columns)
    }

    public subscript(_ id: ModsLimitID) -> Int { values[Int(id.rawValue)] }

    public var entries: [String: Int] {
        Dictionary(uniqueKeysWithValues: ModsLimitID.allCases.map { id in
            (id.key, values[Int(id.rawValue)])
        })
    }

    public var tree: ModsJSON {
        .object(entries.mapValues { ModsJSON.integer(Int64($0)) })
    }
}
