import Foundation

public enum Redactor {
    private static let sensitiveKeyParts = [
        "password", "passphrase", "secret", "credential", "token", "apikey", "authorization",
    ]
    private static let locationKeyParts = [
        "path", "file", "url", "directory", "folder", "destination", "launchurl",
    ]

    public static func redact(_ event: Event) -> Event {
        Event(
            name: event.name,
            level: event.level,
            message: scrub(event.message),
            fields: redact(event.fields),
            location: event.location,
            span: event.span,
        )
    }

    public static func redact(_ fields: Fields) -> Fields {
        var safe: Fields = [:]
        safe.reserveCapacity(fields.count)
        for (key, value) in fields {
            let name = key.lowercased()
            guard !sensitiveKeyParts.contains(where: name.contains),
                  let value = value.publicValue
            else { continue }

            switch value {
            case let .text(text):
                safe[key] = .text(locationKeyParts.contains(where: name.contains)
                    ? maskedLocation(text)
                    : scrub(text))

            default:
                safe[key] = value
            }
        }
        return safe
    }

    public static func maskedLocation(_ value: String) -> String {
        let value = withoutCredential(value)
        if let separator = value.range(of: "://") {
            let hostStart = separator.upperBound
            let remainder = value[hostStart...]
            let hostEnd = remainder.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? value.endIndex
            return "\(value[..<hostEnd])/<redacted>"
        }
        if let slash = value.lastIndex(of: "/") {
            return String(value[value.index(after: slash)...])
        }
        return scrub(value)
    }

    private static func withoutCredential(_ token: String) -> String {
        guard let separator = token.range(of: "://") else { return token }

        let authority = token[separator.upperBound...]
        guard let at = authority.firstIndex(of: "@") else { return token }

        let boundary = authority.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" }
        let insideAuthority = boundary.map { at < $0 } ?? true
        guard insideAuthority else { return token }

        return String(token[..<separator.upperBound]) + String(authority[authority.index(after: at)...])
    }

    public static func scrub(_ text: String) -> String {
        var output = ""
        var cursor = text.startIndex
        while let found = text.range(of: "/Users/", range: cursor ..< text.endIndex) {
            output += text[cursor ..< found.lowerBound]
            let nameEnd = text[found.upperBound...].firstIndex(of: "/") ?? text.endIndex
            output += "/Users/<redacted>"
            cursor = nameEnd
        }
        output += text[cursor...]
        return output
            .split(separator: " ", omittingEmptySubsequences: false)
            .lazy
            .map { token -> String in
                let token = withoutCredential(String(token))
                if token.contains("://"), let cut = token.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                    return "\(token[..<cut])?<redacted>"
                }
                guard let slash = token.firstIndex(of: "/") else { return token }

                let lead = token[..<slash]
                guard lead.allSatisfy({ "\"'([{<".contains($0) }) else { return token }

                if token[slash...].hasPrefix("/Users/<redacted>") {
                    return token
                }
                return token[slash...].split(separator: "/").last.map { String(lead) + String($0) } ?? token
            }
            .joined(separator: " ")
    }
}
