public import Foundation
internal import kernel
import CryptoKit
import Darwin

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
        let hex = if #available(anyAppleOS 26.0, *),
                     let span = try? UTF8Span(validating: encoded.span) {
            String(copying: span)
        } else {
            String(decoding: encoded, as: UTF8.self)
        }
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
