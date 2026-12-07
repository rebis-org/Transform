import Foundation

final class ModsEncoder: Encoder {
    final class Container {
        private(set) var value: ModsJSON
        private let onChange: (ModsJSON) -> Void

        init(_ value: ModsJSON, onChange: @escaping (ModsJSON) -> Void = { _ in }) {
            self.value = value
            self.onChange = onChange
        }

        func assign(_ value: ModsJSON) {
            self.value = value
            onChange(value)
        }

        func ensureObject() {
            guard case .object = value else {
                assign(.object([:]))
                return
            }
        }

        func ensureArray() {
            guard case .array = value else {
                assign(.array([]))
                return
            }
        }

        func set(key: String, _ value: ModsJSON) {
            guard case var .object(fields) = self.value else { return }

            fields[key] = value
            assign(.object(fields))
        }

        func append(_ value: ModsJSON) {
            guard case var .array(values) = self.value else { return }

            values.append(value)
            assign(.array(values))
        }

        func set(index: Int, _ value: ModsJSON) {
            guard case var .array(values) = self.value, values.indices.contains(index) else { return }

            values[index] = value
            assign(.array(values))
        }

        func appendSlot() -> Container {
            guard case var .array(values) = value else { return Container(.null) }

            let index = values.count
            values.append(.null)
            assign(.array(values))
            return Container(.null) { [self] value in set(index: index, value) }
        }

        var count: Int {
            guard case let .array(values) = value else { return 0 }

            return values.count
        }
    }

    let container: Container
    var codingPath: [any CodingKey]
    let userInfo: [CodingUserInfoKey: Any]

    init(codingPath: [any CodingKey] = [], userInfo: [CodingUserInfoKey: Any] = [:]) {
        container = Container(.null)
        self.codingPath = codingPath
        self.userInfo = userInfo
    }

    init(container: Container, codingPath: [any CodingKey], userInfo: [CodingUserInfoKey: Any]) {
        self.container = container
        self.codingPath = codingPath
        self.userInfo = userInfo
    }

    func assign(_ value: ModsJSON) {
        container.assign(value)
    }

    func encode(_ value: some Encodable) throws -> ModsJSON {
        try value.encode(to: self)
        return container.value
    }

    func container<Key>(keyedBy _: Key.Type) -> KeyedEncodingContainer<Key> {
        container.ensureObject()
        return KeyedEncodingContainer(Keyed<Key>(encoder: self))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        container.ensureArray()
        return Unkeyed(encoder: self)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        Single(encoder: self)
    }

    func child(key: String, path: [any CodingKey]) -> ModsEncoder {
        let child = Container(.null) { [container] value in container.set(key: key, value) }
        return ModsEncoder(container: child, codingPath: path, userInfo: userInfo)
    }

    func arrayChild(path: [any CodingKey]) -> ModsEncoder {
        ModsEncoder(container: container.appendSlot(), codingPath: path, userInfo: userInfo)
    }
}

private struct Single: SingleValueEncodingContainer {
    let encoder: ModsEncoder
    var codingPath: [any CodingKey] { encoder.codingPath }

    func encodeNil() { encoder.assign(.null) }
    func encode(_ value: Bool) { encoder.assign(.bool(value)) }
    func encode(_ value: String) { encoder.assign(.string(value)) }

    func encode(_ value: Double) throws {
        guard value.isFinite else { throw encodingError(value) }

        encoder.assign(.number(String(value)))
    }

    func encode(_ value: Float) throws {
        guard value.isFinite else { throw encodingError(value) }

        encoder.assign(.number(String(value)))
    }

    func encode(_ value: Int) { encoder.assign(.number(String(value))) }
    func encode(_ value: Int8) { encoder.assign(.number(String(value))) }
    func encode(_ value: Int16) { encoder.assign(.number(String(value))) }
    func encode(_ value: Int32) { encoder.assign(.number(String(value))) }
    func encode(_ value: Int64) { encoder.assign(.number(String(value))) }
    func encode(_ value: UInt) { encoder.assign(.number(String(value))) }
    func encode(_ value: UInt8) { encoder.assign(.number(String(value))) }
    func encode(_ value: UInt16) { encoder.assign(.number(String(value))) }
    func encode(_ value: UInt32) { encoder.assign(.number(String(value))) }
    func encode(_ value: UInt64) { encoder.assign(.number(String(value))) }

    func encode(_ value: some Encodable) throws {
        try value.encode(to: encoder)
    }

    private func encodingError(_ value: some BinaryFloatingPoint) -> EncodingError {
        .invalidValue(value, .init(codingPath: codingPath, debugDescription: "A non-finite number is not JSON."))
    }
}

private struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: ModsEncoder
    var codingPath: [any CodingKey] { encoder.codingPath }

    mutating func encodeNil(forKey key: Key) { set(.null, forKey: key) }
    mutating func encode(_ value: Bool, forKey key: Key) { set(.bool(value), forKey: key) }
    mutating func encode(_ value: String, forKey key: Key) { set(.string(value), forKey: key) }

    mutating func encode(_ value: Double, forKey key: Key) throws {
        guard value.isFinite else { throw encodingError(value, forKey: key) }

        set(.number(String(value)), forKey: key)
    }

    mutating func encode(_ value: Float, forKey key: Key) throws {
        guard value.isFinite else { throw encodingError(value, forKey: key) }

        set(.number(String(value)), forKey: key)
    }

    mutating func encode(_ value: Int, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: Int8, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: Int16, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: Int32, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: Int64, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: UInt, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: UInt8, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: UInt16, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: UInt32, forKey key: Key) { set(.number(String(value)), forKey: key) }
    mutating func encode(_ value: UInt64, forKey key: Key) { set(.number(String(value)), forKey: key) }

    mutating func encode(_ value: some Encodable, forKey key: Key) throws {
        try value.encode(to: encoder.child(key: key.stringValue, path: codingPath + [key]))
    }

    mutating func nestedContainer<NestedKey>(
        keyedBy _: NestedKey.Type,
        forKey key: Key,
    ) -> KeyedEncodingContainer<NestedKey> {
        let child = encoder.child(key: key.stringValue, path: codingPath + [key])
        child.container.ensureObject()
        return KeyedEncodingContainer(Keyed<NestedKey>(encoder: child))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        let child = encoder.child(key: key.stringValue, path: codingPath + [key])
        child.container.ensureArray()
        return Unkeyed(encoder: child)
    }

    mutating func superEncoder() -> any Encoder {
        encoder.child(key: "super", path: codingPath)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        encoder.child(key: key.stringValue, path: codingPath + [key])
    }

    private func set(_ value: ModsJSON, forKey key: Key) {
        encoder.container.set(key: key.stringValue, value)
    }

    private func encodingError(_ value: some BinaryFloatingPoint, forKey key: Key) -> EncodingError {
        .invalidValue(
            value,
            .init(codingPath: codingPath + [key], debugDescription: "A non-finite number is not JSON."),
        )
    }
}

private struct Unkeyed: UnkeyedEncodingContainer {
    let encoder: ModsEncoder
    var codingPath: [any CodingKey] { encoder.codingPath }
    var count: Int { encoder.container.count }

    mutating func encodeNil() { encoder.container.append(.null) }
    mutating func encode(_ value: Bool) { encoder.container.append(.bool(value)) }
    mutating func encode(_ value: String) { encoder.container.append(.string(value)) }

    mutating func encode(_ value: Double) throws {
        guard value.isFinite else { throw encodingError(value) }

        encoder.container.append(.number(String(value)))
    }

    mutating func encode(_ value: Float) throws {
        guard value.isFinite else { throw encodingError(value) }

        encoder.container.append(.number(String(value)))
    }

    mutating func encode(_ value: Int) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: Int8) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: Int16) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: Int32) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: Int64) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: UInt) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: UInt8) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: UInt16) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: UInt32) { encoder.container.append(.number(String(value))) }
    mutating func encode(_ value: UInt64) { encoder.container.append(.number(String(value))) }

    mutating func encode(_ value: some Encodable) throws {
        try value.encode(to: encoder.arrayChild(path: codingPath))
    }

    mutating func nestedContainer<NestedKey>(keyedBy _: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        let child = encoder.arrayChild(path: codingPath)
        child.container.ensureObject()
        return KeyedEncodingContainer(Keyed<NestedKey>(encoder: child))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        let child = encoder.arrayChild(path: codingPath)
        child.container.ensureArray()
        return Self(encoder: child)
    }

    mutating func superEncoder() -> any Encoder {
        encoder.arrayChild(path: codingPath)
    }

    private func encodingError(_ value: some BinaryFloatingPoint) -> EncodingError {
        .invalidValue(value, .init(codingPath: codingPath, debugDescription: "A non-finite number is not JSON."))
    }
}

final class ModsDecoder: Decoder {
    let value: ModsJSON
    var codingPath: [any CodingKey]
    let userInfo: [CodingUserInfoKey: Any]

    init(value: ModsJSON, codingPath: [any CodingKey] = [], userInfo: [CodingUserInfoKey: Any] = [:]) {
        self.value = value
        self.codingPath = codingPath
        self.userInfo = userInfo
    }

    func container<Key>(keyedBy _: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case let .object(fields) = value else {
            throw DecodingError.typeMismatch(
                [String: ModsJSON].self,
                .init(codingPath: codingPath, debugDescription: "The value is not an object."),
            )
        }

        return KeyedDecodingContainer(KeyedRead<Key>(fields: fields, codingPath: codingPath))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard case let .array(values) = value else {
            throw DecodingError.typeMismatch(
                [ModsJSON].self,
                .init(codingPath: codingPath, debugDescription: "The value is not an array."),
            )
        }

        return UnkeyedRead(values: values, codingPath: codingPath)
    }

    func singleValueContainer() -> any SingleValueDecodingContainer {
        SingleRead(value: value, codingPath: codingPath)
    }
}

private struct SingleRead: SingleValueDecodingContainer {
    let value: ModsJSON
    let codingPath: [any CodingKey]

    func decodeNil() -> Bool { value == .null }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard case let .bool(value) = value else { throw mismatch(type) }

        return value
    }

    func decode(_ type: String.Type) throws -> String {
        guard case let .string(value) = value else { throw mismatch(type) }

        return value
    }

    func decode(_ type: Double.Type) throws -> Double { try number(type) }
    func decode(_ type: Float.Type) throws -> Float { try number(type) }
    func decode(_ type: Int.Type) throws -> Int { try number(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try number(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try number(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try number(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try number(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try number(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try number(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try number(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try number(type) }

    func decode(_ type: UInt64.Type) throws -> UInt64 {
        guard case let .number(token) = value, let value = UInt64(token) else { throw mismatch(type) }

        return value
    }

    func decode<T: Decodable>(_: T.Type) throws -> T {
        try T(from: ModsDecoder(value: value, codingPath: codingPath))
    }

    private func number<T: LosslessStringConvertible>(_ type: T.Type) throws -> T {
        guard case let .number(token) = value, let number = T(token) else { throw mismatch(type) }

        return number
    }

    private func mismatch(_ type: Any.Type) -> DecodingError {
        .typeMismatch(type, .init(codingPath: codingPath, debugDescription: "The value is not \(type)."))
    }
}

private struct KeyedRead<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let fields: [String: ModsJSON]
    let codingPath: [any CodingKey]

    var allKeys: [Key] { fields.keys.compactMap { Key(stringValue: $0) } }

    func contains(_ key: Key) -> Bool { fields[key.stringValue] != nil }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return value == .null
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try read(key, type) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try read(key, type) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try read(key, type) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try read(key, type) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try read(key, type) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try read(key, type) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try read(key, type) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try read(key, type) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try read(key, type) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try read(key, type) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try read(key, type) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try read(key, type) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try read(key, type) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try read(key, type) }

    func decode<T: Decodable>(_: T.Type, forKey key: Key) throws -> T {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return try T(from: ModsDecoder(value: value, codingPath: codingPath + [key]))
    }

    func nestedContainer<NestedKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key,
    ) throws -> KeyedDecodingContainer<NestedKey> {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return try ModsDecoder(value: value, codingPath: codingPath + [key]).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return try ModsDecoder(value: value, codingPath: codingPath + [key]).unkeyedContainer()
    }

    func superDecoder() -> any Decoder {
        ModsDecoder(value: .object(fields), codingPath: codingPath)
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return ModsDecoder(value: value, codingPath: codingPath + [key])
    }

    private func read<T: Decodable>(_ key: Key, _: T.Type) throws -> T {
        guard let value = fields[key.stringValue] else { throw keyError(key) }

        return try T(from: ModsDecoder(value: value, codingPath: codingPath + [key]))
    }

    private func keyError(_ key: Key) -> DecodingError {
        .keyNotFound(key, .init(codingPath: codingPath, debugDescription: "The field \(key.stringValue) is absent."))
    }
}

private struct UnkeyedRead: UnkeyedDecodingContainer {
    let values: [ModsJSON]
    let codingPath: [any CodingKey]
    var currentIndex = 0

    var count: Int? { values.count }
    var isAtEnd: Bool { currentIndex >= values.count }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd else { throw endError() }

        return values[currentIndex] == .null
    }

    mutating func decode<T: Decodable>(_: T.Type) throws -> T {
        guard !isAtEnd else { throw endError() }

        let value = values[currentIndex]
        currentIndex += 1
        return try T(from: ModsDecoder(value: value, codingPath: codingPath))
    }

    mutating func nestedContainer<NestedKey>(
        keyedBy type: NestedKey.Type,
    ) throws -> KeyedDecodingContainer<NestedKey> {
        guard !isAtEnd else { throw endError() }

        let value = values[currentIndex]
        currentIndex += 1
        return try ModsDecoder(value: value, codingPath: codingPath).container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard !isAtEnd else { throw endError() }

        let value = values[currentIndex]
        currentIndex += 1
        return try ModsDecoder(value: value, codingPath: codingPath).unkeyedContainer()
    }

    mutating func superDecoder() throws -> any Decoder {
        guard !isAtEnd else { throw endError() }

        let value = values[currentIndex]
        currentIndex += 1
        return ModsDecoder(value: value, codingPath: codingPath)
    }

    private func endError() -> DecodingError {
        .valueNotFound(ModsJSON.self, .init(codingPath: codingPath, debugDescription: "The array ended."))
    }
}
