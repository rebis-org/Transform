public import Foundation

public enum ModsJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([Self])
    case object([String: Self])

    case raw([UInt8])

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

    public var resolved: Self? {
        guard case let .raw(encoded) = self else { return self }

        return ModsCodec.parse(encoded)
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

    public static func decodeArray<T: ModsWireValue>(_: T.Type, from value: ModsJSON) -> [T]? {
        guard case let .array(values) = value else { return nil }

        var decoded: [T] = []
        decoded.reserveCapacity(values.count)
        for element in values {
            guard let item = T(element) else { return nil }

            decoded.append(item)
        }
        return decoded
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

        case let .raw(encoded):
            bytes.append(contentsOf: encoded)
        }
    }

    public static func writeString(_ text: String, into bytes: inout [UInt8]) {
        bytes.append(0x22)
        let handled = text.utf8.withContiguousStorageIfAvailable { encoded -> Bool in
            unsafe appendEscaped(encoded, into: &bytes)
            return true
        }
        if handled == nil {
            let copy = Array(text.utf8)
            copy.withUnsafeBufferPointer { unsafe appendEscaped($0, into: &bytes) }
        }
        bytes.append(0x22)
    }

    private static func appendEscaped(_ encoded: UnsafeBufferPointer<UInt8>, into bytes: inout [UInt8]) {
        var start = 0
        var index = 0
        while index < encoded.count {
            let byte = unsafe encoded[index]
            guard byte == 0x22 || byte == 0x5C || byte < 0x20 else {
                index += 1
                continue
            }

            if start < index { unsafe bytes.append(contentsOf: encoded[start ..< index]) }

            switch byte {
            case 0x22:
                bytes.append(0x5C)
                bytes.append(0x22)

            case 0x5C:
                bytes.append(0x5C)
                bytes.append(0x5C)

            case 0x08:
                bytes.append(0x5C)
                bytes.append(0x62)

            case 0x0C:
                bytes.append(0x5C)
                bytes.append(0x66)

            case 0x0A:
                bytes.append(0x5C)
                bytes.append(0x6E)

            case 0x0D:
                bytes.append(0x5C)
                bytes.append(0x72)

            case 0x09:
                bytes.append(0x5C)
                bytes.append(0x74)

            default:
                bytes.append(0x5C)
                bytes.append(0x75)
                bytes.append(0x30)
                bytes.append(0x30)
                bytes.append(hexDigits[Int(byte >> 4)])
                bytes.append(hexDigits[Int(byte & 0x0F)])
            }
            start = index + 1
            index += 1
        }
        if start < encoded.count { unsafe bytes.append(contentsOf: encoded[start...]) }
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
}

public protocol ModsWireScalar: Sendable, Equatable {
    static func decode(_ tree: ModsJSON) -> Self?

    var tree: ModsJSON { get }
}

public protocol ModsWireValue: ModsWireScalar {
    init?(_ tree: ModsJSON)
}

extension ModsWireValue {
    public static func decode(_ tree: ModsJSON) -> Self? { Self(tree) }

    public static func validate(_: inout Self) -> Bool { true }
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

public enum ModsBytes {
    public static func findStringSpecial(_ bytes: [UInt8], from start: Int) -> Int {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return bytes.count }

            var index = start
            let quote: UInt64 = 0x2222_2222_2222_2222
            let slash: UInt64 = 0x5C5C_5C5C_5C5C_5C5C
            let low: UInt64 = 0x0101_0101_0101_0101
            let high: UInt64 = 0x8080_8080_8080_8080
            let space: UInt64 = 0x2020_2020_2020_2020
            while index + 8 <= bytes.count {
                let word = unsafe UInt64(littleEndian: UnsafeRawPointer(base.advanced(by: index))
                    .loadUnaligned(as: UInt64.self))
                let quotes = ((word ^ quote) &- low) & ~(word ^ quote) & high
                let slashes = ((word ^ slash) &- low) & ~(word ^ slash) & high
                let controls = (word &- space) & ~word & high
                if (quotes | slashes | controls) != 0 {
                    for lane in 0 ..< 8 {
                        let byte = unsafe base[index + lane]
                        if byte == 0x22 || byte == 0x5C || byte < 0x20 { return index + lane }
                    }
                }
                index += 8
            }
            while index < bytes.count {
                let byte = unsafe base[index]
                if byte == 0x22 || byte == 0x5C || byte < 0x20 { return index }
                index += 1
            }
            return bytes.count
        }
    }
}

public struct ModsJSONScanner {
    public let bytes: [UInt8]
    public var index: Int

    public init(_ bytes: [UInt8], at index: Int = 0) {
        self.bytes = bytes
        self.index = index
    }

    public mutating func skipSpace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x09, 0x0A, 0x0D, 0x20:
                index += 1

            default:
                return
            }
        }
    }

    public mutating func string() -> String? {
        skipSpace()
        guard index < bytes.count, bytes[index] == 0x22 else { return nil }

        index += 1
        let start = index
        let special = ModsBytes.findStringSpecial(bytes, from: start)
        guard special < bytes.count else { return nil }

        if bytes[special] == 0x22 {
            guard let value = String(bytes: bytes[start ..< special], encoding: .utf8) else { return nil }

            index = special + 1
            return value
        }
        guard bytes[special] == 0x5C else { return nil }

        var output = Array(bytes[start ..< special])
        var position = special
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 0x22 {
                index = position + 1
                return String(bytes: output, encoding: .utf8)
            }
            guard byte == 0x5C else {
                guard byte >= 0x20 else { return nil }

                output.append(byte)
                position += 1
                continue
            }

            position += 1
            guard position < bytes.count else { return nil }

            let escaped = bytes[position]
            position += 1
            guard Self.appendEscape(escaped, bytes, &position, &output) else { return nil }
        }
        return nil
    }

    public mutating func integer() -> Int? {
        skipSpace()
        guard index < bytes.count else { return nil }

        var negative = false
        if bytes[index] == 0x2D {
            negative = true
            index += 1
        }
        guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else { return nil }

        var value: Int64 = 0
        while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
            let digit = Int64(bytes[index] - 0x30)
            let (next, overflow) = value.multipliedReportingOverflow(by: 10)
            guard !overflow else { return nil }

            let (sum, carry) = next.addingReportingOverflow(digit)
            guard !carry else { return nil }

            value = sum
            index += 1
        }
        if index < bytes.count, bytes[index] == 0x2E || bytes[index] == 0x65 || bytes[index] == 0x45 {
            return nil
        }
        return Int(exactly: negative ? -value : value)
    }

    public mutating func bool() -> Bool? {
        skipSpace()
        if match([0x74, 0x72, 0x75, 0x65]) { return true }
        if match([0x66, 0x61, 0x6C, 0x73, 0x65]) { return false }

        return nil
    }

    public mutating func unsigned() -> UInt64? {
        guard let value = integer(), value >= 0 else { return nil }

        return UInt64(value)
    }

    public mutating func skipValue() -> Bool {
        skipSpace()
        guard index < bytes.count else { return false }

        switch bytes[index] {
        case 0x22:
            return skipString()

        case 0x7B:
            return skipObject()

        case 0x5B:
            return skipArray()

        case 0x74:
            return match([0x74, 0x72, 0x75, 0x65])

        case 0x66:
            return match([0x66, 0x61, 0x6C, 0x73, 0x65])

        case 0x6E:
            return match([0x6E, 0x75, 0x6C, 0x6C])

        default:
            return skipNumber()
        }
    }

    public mutating func object(_ body: (inout Self, String) -> Bool) -> Bool {
        skipSpace()
        guard index < bytes.count, bytes[index] == 0x7B else { return false }

        index += 1
        skipSpace()
        if index < bytes.count, bytes[index] == 0x7D {
            index += 1
            return true
        }
        while index < bytes.count {
            guard let key = string() else { return false }

            skipSpace()
            guard index < bytes.count, bytes[index] == 0x3A else { return false }

            index += 1
            guard body(&self, key) else { return false }

            skipSpace()
            guard index < bytes.count else { return false }

            if bytes[index] == 0x7D {
                index += 1
                return true
            }
            guard bytes[index] == 0x2C else { return false }

            index += 1
            skipSpace()
        }
        return false
    }

    public mutating func array<T>(_ body: (inout Self) -> T?) -> [T]? {
        skipSpace()
        guard index < bytes.count, bytes[index] == 0x5B else { return nil }

        index += 1
        skipSpace()
        var values: [T] = []
        if index < bytes.count, bytes[index] == 0x5D {
            index += 1
            return values
        }
        while index < bytes.count {
            guard let value = body(&self) else { return nil }

            values.append(value)
            skipSpace()
            guard index < bytes.count else { return nil }

            if bytes[index] == 0x5D {
                index += 1
                return values
            }
            guard bytes[index] == 0x2C else { return nil }

            index += 1
            skipSpace()
        }
        return nil
    }

    private mutating func match(_ literal: [UInt8]) -> Bool {
        guard index + literal.count <= bytes.count else { return false }

        for offset in literal.indices {
            guard bytes[index + offset] == literal[offset] else { return false }
        }
        index += literal.count
        return true
    }

    private mutating func skipString() -> Bool {
        guard index < bytes.count, bytes[index] == 0x22 else { return false }

        index += 1
        while index < bytes.count {
            let special = ModsBytes.findStringSpecial(bytes, from: index)
            guard special < bytes.count else { return false }

            switch bytes[special] {
            case 0x22:
                index = special + 1
                return true

            case 0x5C:
                index = special + 1
                guard index < bytes.count else { return false }

                let escaped = bytes[index]
                index += 1
                if escaped == 0x75 {
                    guard index + 4 <= bytes.count else { return false }

                    for offset in 0 ..< 4 where !Self.hex(bytes[index + offset]) { return false }

                    index += 4
                } else if ![0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74].contains(escaped) {
                    return false
                }

            default:
                return false
            }
        }
        return false
    }

    private mutating func skipObject() -> Bool {
        index += 1
        skipSpace()
        if index < bytes.count, bytes[index] == 0x7D {
            index += 1
            return true
        }
        while index < bytes.count {
            guard skipString() else { return false }

            skipSpace()
            guard index < bytes.count, bytes[index] == 0x3A else { return false }

            index += 1
            guard skipValue() else { return false }

            skipSpace()
            guard index < bytes.count else { return false }

            if bytes[index] == 0x7D {
                index += 1
                return true
            }
            guard bytes[index] == 0x2C else { return false }

            index += 1
            skipSpace()
        }
        return false
    }

    private mutating func skipArray() -> Bool {
        index += 1
        skipSpace()
        if index < bytes.count, bytes[index] == 0x5D {
            index += 1
            return true
        }
        while index < bytes.count {
            guard skipValue() else { return false }

            skipSpace()
            guard index < bytes.count else { return false }

            if bytes[index] == 0x5D {
                index += 1
                return true
            }
            guard bytes[index] == 0x2C else { return false }

            index += 1
            skipSpace()
        }
        return false
    }

    private mutating func skipNumber() -> Bool {
        if index < bytes.count, bytes[index] == 0x2D { index += 1 }
        guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else { return false }

        if bytes[index] == 0x30 {
            index += 1
        } else {
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
        }
        if index < bytes.count, bytes[index] == 0x2E {
            index += 1
            guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else { return false }

            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
        }
        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
            guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else { return false }

            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
        }
        return true
    }

    private static func appendEscape(
        _ escaped: UInt8,
        _ bytes: [UInt8],
        _ position: inout Int,
        _ output: inout [UInt8],
    ) -> Bool {
        switch escaped {
        case 0x22:
            output.append(0x22)

        case 0x5C:
            output.append(0x5C)

        case 0x2F:
            output.append(0x2F)

        case 0x62:
            output.append(0x08)

        case 0x66:
            output.append(0x0C)

        case 0x6E:
            output.append(0x0A)

        case 0x72:
            output.append(0x0D)

        case 0x74:
            output.append(0x09)

        case 0x75:
            guard let scalar = readUnicode(bytes, &position) else { return false }

            output.append(contentsOf: String(scalar).utf8)

        default:
            return false
        }
        return true
    }

    private static func readUnicode(_ bytes: [UInt8], _ position: inout Int) -> Unicode.Scalar? {
        guard let first = readHex4(bytes, &position) else { return nil }

        if (0xD800 ... 0xDBFF).contains(first) {
            guard position + 6 <= bytes.count,
                  bytes[position] == 0x5C,
                  bytes[position + 1] == 0x75 else { return nil }

            position += 2
            guard let low = readHex4(bytes, &position), (0xDC00 ... 0xDFFF).contains(low) else { return nil }

            return Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (low - 0xDC00))
        }
        return Unicode.Scalar(first)
    }

    private static func readHex4(_ bytes: [UInt8], _ position: inout Int) -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }

        var value: UInt32 = 0
        for _ in 0 ..< 4 {
            let byte = bytes[position]
            position += 1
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

    private static func hex(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte) || (0x61 ... 0x66).contains(byte) || (0x41 ... 0x46).contains(byte)
    }
}

public struct ModsEnvelopeFields {
    public let id: Int
    public let status: ModsStatus
    public let message: String?
    public let value: Range<Int>?
}

public enum ModsEnvelope {
    public static func fields(_ bytes: [UInt8]) -> ModsEnvelopeFields? {
        var scanner = ModsJSONScanner(bytes)
        var id: Int?
        var status: ModsStatus?
        var message: String?
        var value: Range<Int>?

        let parsed = scanner.object { scanner, key in
            switch key {
            case "id":
                id = scanner.integer()
                return id != nil

            case "status":
                guard let raw = scanner.string() else { return false }

                status = ModsStatus(rawValue: raw)
                return true

            case "message":
                message = scanner.string()
                return true

            case "value":
                let start = scanner.index
                guard scanner.skipValue() else { return false }

                value = start ..< scanner.index
                return true

            default:
                return scanner.skipValue()
            }
        }
        guard parsed, let id, let status else { return nil }

        return ModsEnvelopeFields(id: id, status: status, message: message, value: value)
    }
}
