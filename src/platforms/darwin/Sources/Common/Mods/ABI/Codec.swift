public enum ModsSchemaError: Error, Sendable, Equatable {
    case shape
    case required(String)
    case type(String)
}

public protocol ModsWireScalar: Sendable, Equatable {
    static func decode(_ tree: ModsJSON) -> Self?

    var tree: ModsJSON { get }
}

public protocol ModsWireValue: ModsWireScalar {
    init?(_ tree: ModsJSON)

    static var schema: ModsSchema<Self> { get }

    static func validate(_ value: inout Self) -> Bool
}

extension ModsWireValue {
    public static func decode(_ tree: ModsJSON) -> Self? { Self(tree) }

    public init?(_ tree: ModsJSON) {
        guard var value = try? Self.schema.decode(tree), Self.validate(&value) else { return nil }

        self = value
    }

    public static func validate(_: inout Self) -> Bool { true }

    public var tree: ModsJSON { Self.schema.encode(self) }
}

public struct ModsSchema<Root: Sendable>: Sendable {
    public struct Field: Sendable {
        let key: String
        let required: Bool
        let encode: @Sendable (Root) -> ModsJSON?
        let decode: @Sendable (ModsJSON, inout Root) throws -> Void
    }

    private let make: @Sendable () -> Root
    private var fields: [Field] = []

    public init(make: @escaping @Sendable () -> Root) {
        self.make = make
    }

    public mutating func field<T: ModsWireScalar>(
        _ key: String,
        get: @escaping @Sendable (Root) -> T,
        set: @escaping @Sendable (inout Root, T) -> Void,
    ) {
        fields.append(Field(
            key: key,
            required: true,
            encode: { get($0).tree },
            decode: { tree, root in
                guard let value = T.decode(tree) else { throw ModsSchemaError.type(key) }

                set(&root, value)
            },
        ))
    }

    public mutating func optional<T: ModsWireScalar>(
        _ key: String,
        get: @escaping @Sendable (Root) -> T?,
        set: @escaping @Sendable (inout Root, T?) -> Void,
        lenient: Bool = false,
    ) {
        fields.append(Field(
            key: key,
            required: false,
            encode: { get($0)?.tree },
            decode: { tree, root in
                if let value = T.decode(tree) {
                    set(&root, value)
                } else if !lenient {
                    throw ModsSchemaError.type(key)
                }
            },
        ))
    }

    public mutating func array<T: ModsWireScalar>(
        _ key: String,
        get: @escaping @Sendable (Root) -> [T],
        set: @escaping @Sendable (inout Root, [T]) -> Void,
    ) {
        fields.append(Field(
            key: key,
            required: false,
            encode: { .array(get($0).map(\.tree)) },
            decode: { tree, root in
                guard let values = tree.arrayValue else { throw ModsSchemaError.type(key) }

                var decoded: [T] = []
                decoded.reserveCapacity(values.count)
                for value in values {
                    guard let element = T.decode(value) else { throw ModsSchemaError.type(key) }

                    decoded.append(element)
                }
                set(&root, decoded)
            },
        ))
    }

    public mutating func dictionary(
        _ key: String,
        get: @escaping @Sendable (Root) -> [String: Int],
        set: @escaping @Sendable (inout Root, [String: Int]) -> Void,
    ) {
        fields.append(Field(
            key: key,
            required: false,
            encode: { .object(get($0).mapValues { .integer(Int64($0)) }) },
            decode: { tree, root in
                guard let fields = tree.objectValue else { throw ModsSchemaError.type(key) }

                var decoded: [String: Int] = [:]
                decoded.reserveCapacity(fields.count)
                for (name, value) in fields {
                    guard let integer = value.integerValue else { continue }

                    decoded[name] = Int(clamping: integer)
                }
                set(&root, decoded)
            },
        ))
    }

    func decode(_ tree: ModsJSON) throws -> Root {
        guard case let .object(values) = tree else { throw ModsSchemaError.shape }

        var root = make()
        for field in fields {
            if let value = values[field.key] {
                try field.decode(value, &root)
            } else if field.required {
                throw ModsSchemaError.required(field.key)
            }
        }
        return root
    }

    func encode(_ root: Root) -> ModsJSON {
        var values: [String: ModsJSON] = [:]
        values.reserveCapacity(fields.count)
        for field in fields {
            guard let value = field.encode(root) else { continue }

            values[field.key] = value
        }
        return .object(values)
    }
}

extension ModsJSON: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> ModsJSON? { tree }

    public var tree: ModsJSON { self }
}

extension String: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> String? { tree.stringValue }

    public var tree: ModsJSON { .string(self) }
}

extension Int: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Int? { tree.integerValue.map(Self.init) }

    public var tree: ModsJSON { .number(String(self)) }
}

extension UInt64: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> UInt64? {
        guard case let .number(token) = tree else { return nil }

        return UInt64(token)
    }

    public var tree: ModsJSON { .number(String(self)) }
}

extension Bool: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Bool? { tree.boolValue }

    public var tree: ModsJSON { .bool(self) }
}

extension ModsStatus: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Self? {
        tree.stringValue.map(Self.init(rawValue:))
    }

    public var tree: ModsJSON { .string(rawValue) }
}

extension ModsFrontend: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Self? {
        tree.stringValue.flatMap(Self.init(rawValue:))
    }

    public var tree: ModsJSON { .string(rawValue) }
}
