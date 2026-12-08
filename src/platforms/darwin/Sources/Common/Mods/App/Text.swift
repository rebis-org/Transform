public enum ModsText {
    public static func truncated(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }

        if #available(macOS 26.0, *) {
            return modernTruncated(value, limit: limit)
        }

        return legacyTruncated(value, limit: limit)
    }

    public static func sanitized(_ value: consuming String, limit: Int) -> String {
        if #available(macOS 26.0, *) {
            return modernSanitized(value, limit: limit)
        }

        return legacySanitized(value, limit: limit)
    }

    public static func isDisplayable(_ value: String?, limit: Int) -> Bool {
        guard let value else { return true }

        if #available(macOS 26.0, *) {
            let span = value.utf8.span
            guard span.count <= limit else { return false }

            var index = 0
            while index < span.count {
                let byte = span[index]
                if byte < 0x20 || byte == 0x7F { return false }

                index += 1
            }
            return true
        }

        return value.utf8.count <= limit
            && value.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
    }

    @available(macOS 26.0, *)
    private static func modernTruncated(_ value: String, limit: Int) -> String {
        let span = value.utf8.span
        guard span.count > limit else { return value }

        var end = limit
        while end > 0, span[end] & 0b1100_0000 == 0b1000_0000 {
            end -= 1
        }
        return span.extracting(first: end).withUnsafeBufferPointer { buffer in
            unsafe String(decoding: buffer, as: UTF8.self)
        }
    }

    private static func legacyTruncated(_ value: String, limit: Int) -> String {
        var result = ""
        result.reserveCapacity(limit)
        var used = 0
        for scalar in value.unicodeScalars {
            let width = utf8Width(of: scalar)
            guard used + width <= limit else { break }

            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
    }

    @available(macOS 26.0, *)
    private static func modernSanitized(_ value: borrowing String, limit: Int) -> String {
        let utf8 = unsafe UTF8Span(unchecked: value.utf8.span, isKnownASCII: false)
        var iterator = utf8.makeUnicodeScalarIterator()
        var result = ""
        result.reserveCapacity(limit)
        var used = 0
        while let scalar = iterator.next() {
            guard scalar.value >= 0x20, scalar.value != 0x7F else { continue }

            let width = utf8Width(of: scalar)
            guard used + width <= limit else { break }

            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
    }

    private static func legacySanitized(_ value: borrowing String, limit: Int) -> String {
        var result = ""
        result.reserveCapacity(limit)
        var used = 0
        for scalar in value.unicodeScalars {
            guard scalar.value >= 0x20, scalar.value != 0x7F else { continue }

            let width = utf8Width(of: scalar)
            guard used + width <= limit else { break }

            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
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
