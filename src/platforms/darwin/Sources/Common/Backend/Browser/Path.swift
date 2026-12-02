public enum ArchivePath {
    static func components(of path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    static func join(_ components: some Sequence<String>) -> String {
        components.joined(separator: "/")
    }

    static func normalized(_ path: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(path.utf8.count)
        var separator = false
        for byte in path.utf8 {
            if byte == 0x2F {
                if !bytes.isEmpty { separator = true }
            } else {
                if separator {
                    bytes.append(0x2F)
                    separator = false
                }
                bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func name(of path: String) -> String {
        let bytes = path.utf8
        var end = bytes.endIndex
        while end > bytes.startIndex {
            let previous = bytes.index(before: end)
            if bytes[previous] != 0x2F { break }

            end = previous
        }
        guard end > bytes.startIndex else { return "" }

        var start = end
        while start > bytes.startIndex {
            let previous = bytes.index(before: start)
            if bytes[previous] == 0x2F { break }

            start = previous
        }
        return String(decoding: bytes[start ..< end], as: UTF8.self)
    }

    public static func parent(of path: String) -> String {
        let bytes = path.utf8
        var end = bytes.endIndex
        while end > bytes.startIndex {
            let previous = bytes.index(before: end)
            if bytes[previous] != 0x2F { break }

            end = previous
        }
        var component = end
        while component > bytes.startIndex {
            let previous = bytes.index(before: component)
            if bytes[previous] == 0x2F { break }

            component = previous
        }
        var parentEnd = component
        while parentEnd > bytes.startIndex {
            let previous = bytes.index(before: parentEnd)
            if bytes[previous] != 0x2F { break }

            parentEnd = previous
        }
        return String(decoding: bytes[bytes.startIndex ..< parentEnd], as: UTF8.self)
    }
}
