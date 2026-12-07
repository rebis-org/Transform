public enum ModsValidator {
    public static func status(of manifest: ModsManifest) -> ModsStatus? {
        guard manifest.schema == ModsABI.manifestSchema,
              manifest.abi.minimum <= ModsABI.version,
              manifest.abi.maximum >= ModsABI.version else {
            return .unsupported
        }
        guard validIdentifier(manifest.id),
              validName(manifest.name),
              validVersion(manifest.version),
              validEntry(manifest.entry) else {
            return .invalidRequest
        }

        return status(of: manifest.capabilities)
    }

    public static func status(of references: [ModsCapabilityRef]) -> ModsStatus? {
        for reference in references {
            guard let id = ModsCapabilityID(name: reference.capability) else { return .unsupported }

            let descriptor = ModsABI.capability(id)
            guard !descriptor.isReserved, descriptor.version == reference.version else {
                return .unsupported
            }
        }
        return nil
    }

    public static func status(of hello: ModsHello) -> ModsStatus? {
        guard hello.abi == ModsABI.version else { return .unsupported }
        guard !hello.hostVersion.isEmpty, !hello.capabilities.isEmpty else { return .invalidRequest }
        guard hello.capabilities.count == ModsABI.active.count else { return .unsupported }

        let names = hello.capabilities.map(\.capability)
        guard Set(names).count == names.count else { return .invalidRequest }

        return status(of: hello.capabilities)
    }

    public static func validIdentifier(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64,
              let first = bytes.first, let last = bytes.last,
              isLetterOrDigit(first), isLetterOrDigit(last) else { return false }

        var previous: UInt8?
        for byte in bytes {
            if isSeparator(byte) {
                guard let previous, !isSeparator(previous) else { return false }
            } else {
                guard isLetterOrDigit(byte) else { return false }
            }
            previous = byte
        }
        return true
    }

    public static func validName(_ value: String) -> Bool {
        let bound = ModsABI.limit(.labelBytes).maximum
        return !value.isEmpty && value.utf8.count <= bound
            && value.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
    }

    public static func validVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, isASCIIDigits(parts[0]), isASCIIDigits(parts[1]) else { return false }

        let patch = parts[2]
        let core = patch.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard isASCIIDigits(core[0]) else { return false }
        guard core.count == 1 else { return validSuffix(core[1]) }

        return true
    }

    public static func validEntry(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("/"), value.utf8.count <= 512 else { return false }

        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && !part.contains("\\") && !part.contains(":")
                && part.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
        }
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
    }

    private static func isSeparator(_ byte: UInt8) -> Bool {
        byte == 0x2E || byte == 0x2D
    }

    private static func isASCIIDigits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    private static func validSuffix(_ value: Substring) -> Bool {
        let segments = value.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "-" }
        guard !segments.isEmpty else { return false }

        for segment in segments {
            guard !segment.isEmpty, segment.utf8.allSatisfy(isASCIIAlphaNumeric(_:)) else { return false }
        }
        return true
    }

    private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x61 && byte <= 0x7A)
            || (byte >= 0x41 && byte <= 0x5A)
    }
}
