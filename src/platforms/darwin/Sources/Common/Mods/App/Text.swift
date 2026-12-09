public enum ModsText {
    public static func truncated(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }

        return unsafe withUTF8(value) { buffer -> String? in
            guard buffer.count > limit else { return value }

            var end = limit
            while end > 0, unsafe buffer[end] & 0b1100_0000 == 0b1000_0000 {
                end -= 1
            }
            return unsafe String(decoding: buffer[..<end], as: UTF8.self)
        } ?? value
    }

    public static func sanitized(_ value: consuming String, limit: Int) -> String {
        if #available(macOS 26.0, *) {
            let utf8 = unsafe UTF8Span(unchecked: value.utf8.span, isKnownASCII: false)
            var iterator = utf8.makeUnicodeScalarIterator()
            return sanitized(limit: limit) { iterator.next() }
        }

        var iterator = value.unicodeScalars.makeIterator()
        return sanitized(limit: limit) { iterator.next() }
    }

    public static func isDisplayable(_ value: String?, limit: Int) -> Bool {
        guard let value else { return true }

        return unsafe withUTF8(value) { buffer in
            guard buffer.count <= limit else { return false }

            for index in 0 ..< buffer.count {
                let byte = unsafe buffer[index]
                if byte < 0x20 || byte == 0x7F { return false }
            }
            return true
        } ?? false
    }

    private static func sanitized(limit: Int, next: () -> Unicode.Scalar?) -> String {
        var result = ""
        result.reserveCapacity(limit)
        var used = 0
        while let scalar = next() {
            guard scalar.value >= 0x20, scalar.value != 0x7F else { continue }

            let width = utf8Width(of: scalar)
            guard used + width <= limit else { break }

            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
    }

    private static func withUTF8<R>(_ value: String, _ body: (UnsafeBufferPointer<UInt8>) -> R?) -> R? {
        if #available(macOS 26.0, *) {
            return value.utf8Span.span.withUnsafeBufferPointer { buffer in unsafe body(buffer) }
        }
        if let result = value.utf8.withContiguousStorageIfAvailable({ buffer in unsafe body(buffer) }) {
            return result
        }

        let bytes = Array(value.utf8)
        return bytes.withUnsafeBufferPointer { buffer in unsafe body(buffer) }
    }

    private static func utf8Width(of scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case ..<0x80:
            1

        case ..<0x800:
            2

        case ..<0x10000:
            3

        default:
            4
        }
    }
}
