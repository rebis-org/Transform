public import Foundation

public enum ModsJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([Self])
    case object([String: Self])

    public static func integer(_ value: Int64) -> Self { .number(String(value)) }

    public subscript(key: String) -> Self? {
        guard case let .object(fields) = self else { return nil }

        return fields[key]
    }

    public var stringValue: String? {
        guard case let .string(value) = self else { return nil }

        return value
    }

    public var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }

        return value
    }

    public var integerValue: Int64? {
        guard case let .number(token) = self,
              !token.contains("."), !token.contains("e"), !token.contains("E") else { return nil }

        return Int64(token)
    }

    public var doubleValue: Double? {
        guard case let .number(token) = self else { return nil }

        return Double(token)
    }

    public var arrayValue: [Self]? {
        guard case let .array(value) = self else { return nil }

        return value
    }

    public var objectValue: [String: Self]? {
        guard case let .object(value) = self else { return nil }

        return value
    }
}

extension ModsJSON {
    public func text(_ key: String) -> String? { self[key]?.stringValue }

    public func int(_ key: String) -> Int? { self[key]?.integerValue.map(Int.init) }

    public func list(_ key: String) -> [Self]? { self[key]?.arrayValue }
}

public enum ModsCodec {
    static let maxDepth = 64

    public static func parse(_ data: Data) -> ModsJSON? {
        if #available(macOS 26.0, *) {
            return parse(data.span)
        }
        return parse([UInt8](data))
    }

    public static func parse(_ bytes: [UInt8]) -> ModsJSON? {
        if #available(macOS 26.0, *) {
            return parse(bytes.span)
        }
        return bytes.withUnsafeBufferPointer { buffer in
            parse(unsafe Span<UInt8>(_unsafeElements: buffer))
        }
    }

    public static func parse(_ span: Span<UInt8>) -> ModsJSON? {
        var index = 0
        var depth = 0
        guard let value = readValue(span, &index, depth: &depth) else { return nil }

        skipSpace(span, &index)
        return index == span.count ? value : nil
    }

    public static func emit(_ value: borrowing ModsJSON) -> [UInt8] {
        var bytes: [UInt8] = []
        write(value, into: &bytes)
        return bytes
    }

    public static func encode(_ value: some ModsWireValue) -> ModsJSON? { value.tree }

    public static func encode(_ value: some Encodable) -> ModsJSON? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }

        return parse(data)
    }

    public static func decode<T: Decodable>(_: T.Type, from value: ModsJSON) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(emit(value)))
    }

    private static func skipSpace(_ span: Span<UInt8>, _ index: inout Int) {
        while index < span.count, span[index] == 0x20 || span[index] == 0x09
            || span[index] == 0x0A || span[index] == 0x0D {
            index += 1
        }
    }

    private static func readValue(_ span: Span<UInt8>, _ index: inout Int, depth: inout Int) -> ModsJSON? {
        guard depth < maxDepth else { return nil }

        depth += 1
        defer { depth -= 1 }

        skipSpace(span, &index)
        guard index < span.count else { return nil }

        switch span[index] {
        case 0x6E:
            return readLiteral([0x6E, 0x75, 0x6C, 0x6C], span, &index) ? .null : nil

        case 0x74:
            return readLiteral([0x74, 0x72, 0x75, 0x65], span, &index) ? .bool(true) : nil

        case 0x66:
            return readLiteral([0x66, 0x61, 0x6C, 0x73, 0x65], span, &index) ? .bool(false) : nil

        case 0x22:
            return readString(span, &index).map(ModsJSON.string)

        case 0x5B:
            return readArray(span, &index, depth: &depth).map(ModsJSON.array)

        case 0x7B:
            return readObject(span, &index, depth: &depth).map(ModsJSON.object)

        default:
            return readNumber(span, &index).map(ModsJSON.number)
        }
    }

    private static func readLiteral(
        _ word: [UInt8],
        _ span: Span<UInt8>,
        _ index: inout Int,
    ) -> Bool {
        guard index + word.count <= span.count else { return false }

        for (offset, byte) in word.enumerated() {
            guard span[index + offset] == byte else { return false }
        }
        index += word.count
        return true
    }

    private static func readNumber(_ span: Span<UInt8>, _ index: inout Int) -> String? {
        let start = index
        if index < span.count, span[index] == 0x2D { index += 1 }
        guard index < span.count, span[index] >= 0x30, span[index] <= 0x39 else { return nil }

        if span[index] == 0x30 {
            index += 1
        } else {
            while index < span.count, span[index] >= 0x30, span[index] <= 0x39 { index += 1 }
        }
        if index < span.count, span[index] == 0x2E {
            index += 1
            guard index < span.count, span[index] >= 0x30, span[index] <= 0x39 else { return nil }

            while index < span.count, span[index] >= 0x30, span[index] <= 0x39 { index += 1 }
        }
        if index < span.count, span[index] == 0x65 || span[index] == 0x45 {
            index += 1
            if index < span.count, span[index] == 0x2B || span[index] == 0x2D { index += 1 }
            guard index < span.count, span[index] >= 0x30, span[index] <= 0x39 else { return nil }

            while index < span.count, span[index] >= 0x30, span[index] <= 0x39 { index += 1 }
        }
        var token: [UInt8] = []
        token.reserveCapacity(index - start)
        for position in start ..< index { token.append(span[position]) }
        return String(bytes: token, encoding: .utf8)
    }

    private static func readString(_ span: Span<UInt8>, _ index: inout Int) -> String? {
        guard span[index] == 0x22 else { return nil }

        index += 1
        var bytes: [UInt8] = []
        while index < span.count {
            let byte = span[index]
            if byte == 0x22 {
                index += 1
                return String(bytes: bytes, encoding: .utf8)
            }
            if byte == 0x5C {
                index += 1
                guard index < span.count else { return nil }

                let escaped = span[index]
                index += 1
                switch escaped {
                case 0x22:
                    bytes.append(0x22)

                case 0x5C:
                    bytes.append(0x5C)

                case 0x2F:
                    bytes.append(0x2F)

                case 0x62:
                    bytes.append(0x08)

                case 0x66:
                    bytes.append(0x0C)

                case 0x6E:
                    bytes.append(0x0A)

                case 0x72:
                    bytes.append(0x0D)

                case 0x74:
                    bytes.append(0x09)

                case 0x75:
                    guard let decoded = readUnicode(span, &index) else { return nil }

                    bytes.append(contentsOf: decoded)

                default:
                    return nil
                }
                continue
            }
            guard byte >= 0x20 else { return nil }

            bytes.append(byte)
            index += 1
        }
        return nil
    }

    private static func readUnicode(_ span: Span<UInt8>, _ index: inout Int) -> [UInt8]? {
        guard let first = readHex4(span, &index) else { return nil }

        if (0xD800 ... 0xDBFF).contains(first) {
            guard index + 6 <= span.count, span[index] == 0x5C, span[index + 1] == 0x75 else { return nil }

            index += 2
            guard let low = readHex4(span, &index), (0xDC00 ... 0xDFFF).contains(low),
                  let scalar = Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (low - 0xDC00)) else {
                return nil
            }

            return Array(String(scalar).utf8)
        }
        guard let scalar = Unicode.Scalar(first) else { return nil }

        return Array(String(scalar).utf8)
    }

    private static func readHex4(_ span: Span<UInt8>, _ index: inout Int) -> UInt32? {
        guard index + 4 <= span.count else { return nil }

        var value: UInt32 = 0
        for _ in 0 ..< 4 {
            let byte = span[index]
            index += 1
            let digit: UInt32? = switch byte {
            case 0x30 ... 0x39:
                UInt32(byte - 0x30)

            case 0x61 ... 0x66:
                UInt32(byte - 0x61) + 10

            case 0x41 ... 0x46:
                UInt32(byte - 0x41) + 10

            default:
                nil
            }
            guard let digit else { return nil }

            value = (value << 4) | digit
        }
        return value
    }

    private static func readArray(_ span: Span<UInt8>, _ index: inout Int, depth: inout Int) -> [ModsJSON]? {
        index += 1
        var values: [ModsJSON] = []
        skipSpace(span, &index)
        if index < span.count, span[index] == 0x5D {
            index += 1
            return values
        }
        while index < span.count {
            guard let value = readValue(span, &index, depth: &depth) else { return nil }

            values.append(value)
            skipSpace(span, &index)
            guard index < span.count else { return nil }

            if span[index] == 0x5D {
                index += 1
                return values
            }
            guard span[index] == 0x2C else { return nil }

            index += 1
        }
        return nil
    }

    private static func readObject(_ span: Span<UInt8>, _ index: inout Int, depth: inout Int) -> [String: ModsJSON]? {
        index += 1
        var fields: [String: ModsJSON] = [:]
        skipSpace(span, &index)
        if index < span.count, span[index] == 0x7D {
            index += 1
            return fields
        }
        while index < span.count {
            guard let key = readString(span, &index) else { return nil }

            skipSpace(span, &index)
            guard index < span.count, span[index] == 0x3A else { return nil }

            index += 1
            guard let value = readValue(span, &index, depth: &depth) else { return nil }

            fields[key] = value
            skipSpace(span, &index)
            guard index < span.count else { return nil }

            if span[index] == 0x7D {
                index += 1
                return fields
            }
            guard span[index] == 0x2C else { return nil }

            index += 1
            skipSpace(span, &index)
        }
        return nil
    }

    private static func write(_ value: ModsJSON, into bytes: inout [UInt8]) {
        switch value {
        case .null:
            bytes.append(contentsOf: "null".utf8)

        case let .bool(flag):
            bytes.append(contentsOf: (flag ? "true" : "false").utf8)

        case let .number(token):
            bytes.append(contentsOf: token.utf8)

        case let .string(text):
            writeString(text, into: &bytes)

        case let .array(values):
            bytes.append(0x5B)
            for (offset, item) in values.enumerated() {
                if offset > 0 { bytes.append(0x2C) }
                write(item, into: &bytes)
            }
            bytes.append(0x5D)

        case let .object(fields):
            bytes.append(0x7B)
            for (offset, field) in fields.sorted(by: { $0.key < $1.key }).enumerated() {
                if offset > 0 { bytes.append(0x2C) }
                writeString(field.key, into: &bytes)
                bytes.append(0x3A)
                write(field.value, into: &bytes)
            }
            bytes.append(0x7D)
        }
    }

    private static func writeString(_ text: String, into bytes: inout [UInt8]) {
        bytes.append(0x22)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22:
                bytes.append(contentsOf: #"\""#.utf8)

            case 0x5C:
                bytes.append(contentsOf: #"\\"#.utf8)

            case 0x08:
                bytes.append(contentsOf: #"\b"#.utf8)

            case 0x0C:
                bytes.append(contentsOf: #"\f"#.utf8)

            case 0x0A:
                bytes.append(contentsOf: #"\n"#.utf8)

            case 0x0D:
                bytes.append(contentsOf: #"\r"#.utf8)

            case 0x09:
                bytes.append(contentsOf: #"\t"#.utf8)

            case 0x00 ... 0x1F:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                bytes.append(contentsOf: "\\u".utf8)
                bytes.append(contentsOf: Array(repeating: 0x30, count: 4 - hex.utf8.count))
                bytes.append(contentsOf: hex.utf8)

            default:
                bytes.append(contentsOf: String(scalar).utf8)
            }
        }
        bytes.append(0x22)
    }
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
        guard var value = Self.schema.decode(tree), Self.validate(&value) else { return nil }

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
        let decode: @Sendable (ModsJSON, inout Root) -> Bool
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
                guard let value = T.decode(tree) else { return false }

                set(&root, value)
                return true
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
                guard let value = T.decode(tree) else { return lenient }

                set(&root, value)
                return true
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
                guard let values = tree.arrayValue else { return false }

                var decoded: [T] = []
                decoded.reserveCapacity(values.count)
                for value in values {
                    guard let element = T.decode(value) else { return false }

                    decoded.append(element)
                }
                set(&root, decoded)
                return true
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
                guard let fields = tree.objectValue else { return false }

                var decoded: [String: Int] = [:]
                decoded.reserveCapacity(fields.count)
                for (name, value) in fields {
                    guard let integer = value.integerValue else { continue }

                    decoded[name] = Int(clamping: integer)
                }
                set(&root, decoded)
                return true
            },
        ))
    }

    func decode(_ tree: ModsJSON) -> Root? {
        guard case let .object(values) = tree else { return nil }

        var root = make()
        for field in fields {
            if let value = values[field.key] {
                guard field.decode(value, &root) else { return nil }
            } else if field.required {
                return nil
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
