public import Foundation
public import SwiftProtobuf
internal import kernel
import CryptoKit
import Darwin

public enum RecordFrame {
    public static let headerBytes = 4
    public static let streamFileExtension = "pblog"

    public enum Failure: Swift.Error, Equatable, Sendable {
        case documentTooLarge
    }

    public static func wrap(_ body: Data) throws(Failure) -> Data {
        guard let length = UInt32(exactly: body.count) else { throw Failure.documentTooLarge }

        var data = Data(capacity: headerBytes + body.count)
        for shift in 0 ..< headerBytes {
            data.append(UInt8(truncatingIfNeeded: length >> (shift * 8)))
        }
        data.append(body)
        return data
    }
}

public struct RecordFrameReader {
    private let data: Data
    private var offset = 0

    public init(_ data: Data) {
        self.data = data
    }

    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }

        self.init(data)
    }

    public mutating func next<Message: SwiftProtobuf.Message>(_: Message.Type) -> Message? {
        let bytes = data.span.bytes
        while offset + RecordFrame.headerBytes <= bytes.byteCount {
            var length = 0
            for shift in 0 ..< RecordFrame.headerBytes {
                length |= Int(bytes[offset + shift]) << (shift * 8)
            }
            let begin = offset + RecordFrame.headerBytes
            let end = begin + length
            guard end <= bytes.byteCount else { return nil }

            offset = end
            if let message = try? Message(serializedBytes: bytes.extracting(begin ..< end)) {
                return message
            }
        }
        return nil
    }
}

extension Message {
    public init(serializedBytesAt url: URL) throws {
        self.init()
        try merge(serializedBytes: Data(contentsOf: url))
    }

    public func writeAtomically(to url: URL) throws {
        try serializedData().write(to: url, options: .atomic)
    }
}

private let fnvOffset: UInt64 = 0xCBF2_9CE4_8422_2325
private let fnvPrime: UInt64 = 0x100_0000_01B3

private func fnv1a(_ value: String) -> UInt64 {
    value.utf8.reduce(fnvOffset) { ($0 ^ UInt64($1)) &* fnvPrime }
}

public enum Hex: Sendable {
    public static func encode(_ bytes: some Sequence<UInt8>, truncatedTo prefixLength: Int? = nil)
        -> String {
        let clamped = prefixLength.map { max($0, 0) }
        let shown: [UInt8] = clamped.map { Array(bytes.prefix(($0 + 1) / 2)) } ?? Array(bytes)
        var text = [UInt8](repeating: 0, count: kernel_codec_encoded_size(KERNEL_CODEC_HEX, shown.count))
        var used = 0
        let status = text.withUnsafeMutableBufferPointer { buffer in
            var out = unsafe kernel_out(ptr: buffer.baseAddress, capacity: buffer.count, used: 0)
            let result = shown.withUnsafeBufferPointer { source in
                unsafe kernel_codec_encode(
                    KERNEL_CODEC_HEX, kernel_slice(ptr: source.baseAddress, len: source.count), &out,
                )
            }
            used = unsafe out.used
            return result
        }
        guard status == KERNEL_STATUS_OK else { return "" }

        let written = used

        let encoded = text[..<written]
        let hex = String(decodingUTF8: encoded)
        return clamped.map { String(hex.prefix($0)) } ?? hex
    }

    public static func encode(_ value: UInt64, truncatedTo prefixLength: Int? = nil) -> String {
        encode((0 ..< 8).map { UInt8(truncatingIfNeeded: value >> (56 - $0 * 8)) }, truncatedTo: prefixLength)
    }
}

public enum Digest: Sendable {
    public static func hex(_ value: String, truncatedTo prefixLength: Int? = nil) -> String {
        hex(Data(value.utf8), truncatedTo: prefixLength)
    }

    public static func hex(_ data: Data, truncatedTo prefixLength: Int? = nil) -> String {
        Hex.encode(CryptoKit.SHA256.hash(data: data), truncatedTo: prefixLength)
    }
}

public func mask(_ value: String) -> String {
    if value.isEmpty { "[empty]" } else { "‹\(Hex.encode(fnv1a(value), truncatedTo: 10))›" }
}

public enum Zeroize: Sendable {
    public static func erase(_ pointer: UnsafeMutableRawPointer, byteCount: Int) {
        guard byteCount > 0 else {
            return
        }

        unsafe _ = memset_s(pointer, byteCount, 0, byteCount)
    }

    public static func erase(_ buffer: UnsafeMutableRawBufferPointer) {
        guard let baseAddress = buffer.baseAddress else {
            return
        }

        unsafe erase(baseAddress, byteCount: buffer.count)
    }

    public static func erase(_ data: inout Data) {
        unsafe data.withUnsafeMutableBytes { raw in
            unsafe erase(raw)
        }
    }

    public static func erase(_ elements: inout [some FixedWidthInteger & UnsignedInteger]) {
        elements.withUnsafeMutableBytes { raw in
            unsafe erase(raw)
        }
    }
}

extension UnsafeMutableRawBufferPointer {
    public func zeroize() {
        unsafe Zeroize.erase(self)
    }
}

extension Array where Element: FixedWidthInteger & UnsignedInteger {
    public mutating func zeroize() {
        Zeroize.erase(&self)
    }
}

extension Data {
    public mutating func zeroize() {
        Zeroize.erase(&self)
    }
}

extension String {
    package init(decodingUTF8 data: Data) {
        if #available(anyAppleOS 26.0, *), let span = try? UTF8Span(validating: data.span) {
            self = String(copying: span)
        } else {
            self = String(decoding: data, as: UTF8.self)
        }
    }

    package init(decodingUTF8 bytes: ArraySlice<UInt8>) {
        if #available(anyAppleOS 26.0, *), let span = try? UTF8Span(validating: bytes.span) {
            self = String(copying: span)
        } else {
            self = String(decoding: bytes, as: UTF8.self)
        }
    }
}

public enum JSON {
    public enum Style: Sendable {
        case plain
        case sortedKeys
        case sortedKeysWithISOTimestamps
    }

    public static func encode(_ value: some Encodable, style: Style = .sortedKeys) throws -> Data {
        try coder(style).encode(value)
    }

    public static func decode<T: Decodable>(
        _ type: T.Type,
        from data: Data,
        style: Style = .plain,
    ) throws -> T {
        try coder(style).decode(type, from: data)
    }

    private static let plain = Coder(.plain)
    private static let sorted = Coder(.sortedKeys)
    private static let timestamped = Coder(.sortedKeysWithISOTimestamps)

    private static func coder(_ style: Style) -> Coder {
        switch style {
        case .plain:
            plain

        case .sortedKeys:
            sorted

        case .sortedKeysWithISOTimestamps:
            timestamped
        }
    }

    private final class Coder: @unchecked Sendable {
        private let lock = NSLock()
        private let encoder: JSONEncoder
        private let decoder: JSONDecoder

        init(_ style: Style) {
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            switch style {
            case .plain:
                encoder.outputFormatting = [.withoutEscapingSlashes]

            case .sortedKeys:
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

            case .sortedKeysWithISOTimestamps:
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                encoder.dateEncodingStrategy = .custom { date, encoder in
                    var container = encoder.singleValueContainer()
                    try container.encode(date.formatted(format))
                }
                decoder.dateDecodingStrategy = .custom { decoder in
                    let text = try decoder.singleValueContainer().decode(String.self)
                    guard let date = try? format.parse(text) else {
                        throw DecodingError.dataCorrupted(.init(
                            codingPath: decoder.codingPath,
                            debugDescription: "Not an ISO 8601 instant: \(text)",
                        ))
                    }

                    return date
                }
            }
            self.encoder = encoder
            self.decoder = decoder
        }

        func encode(_ value: some Encodable) throws -> Data {
            lock.lock()
            defer { lock.unlock() }
            return try encoder.encode(value)
        }

        func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
            lock.lock()
            defer { lock.unlock() }
            return try decoder.decode(type, from: data)
        }
    }
}
