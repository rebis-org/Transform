public import Foundation

public enum ModsWasmLimits {
    private static let pageBytes: UInt64 = 65_536
    private static let magic: [UInt8] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]

    public static func validate(_ source: Data, limitBytes: Int) -> ModsStatus? {
        guard limitBytes >= 0 else { return .invalidRequest }

        let bytes = [UInt8](source)
        guard bytes.starts(with: magic) else { return .invalidData }

        var reader = Reader(bytes)
        reader.index = magic.count

        while true {
            guard let id = reader.byte() else { break }
            guard let size = reader.unsigned(), let end = reader.offset(by: Int(size)) else { return .invalidData }

            if id == 5 {
                var section = reader
                section.end = end
                if let refusal = memoryLimit(&section, limitBytes: limitBytes) {
                    return refusal
                }
            }
            reader.index = end
        }
        return nil
    }

    private static func memoryLimit(_ reader: inout Reader, limitBytes: Int) -> ModsStatus? {
        guard let count = reader.unsigned() else { return .invalidData }

        for _ in 0 ..< count {
            guard let flags = reader.unsigned(), reader.unsigned() != nil, flags & 1 != 0, let declared = reader.unsigned() else { return .invalidData }

            if UInt64(declared) * pageBytes > UInt64(limitBytes) {
                return .resourceLimit
            }
        }
        return nil
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var end: Int

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            end = bytes.count
        }

        mutating func byte() -> UInt8? {
            guard index < end else { return nil }

            defer { index += 1 }
            return bytes[index]
        }

        mutating func unsigned() -> UInt32? {
            var result: UInt32 = 0
            var shift: UInt32 = 0
            while shift < 32 {
                guard let byte = byte() else { return nil }

                let payload = UInt32(byte & 0x7F)
                if shift == 28, payload > 0x0F { return nil }

                result |= payload << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        func offset(by count: Int) -> Int? {
            let next = index + count
            return next <= end ? next : nil
        }
    }
}
