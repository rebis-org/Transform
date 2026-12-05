public struct Markup: Sendable {
    let roots: [MarkupNode]

    public var title: String? {
        func find(_ nodes: [MarkupNode]) -> MarkupNode? {
            for node in nodes {
                if node.tag == "h1" { return node }

                if let found = find(node.children) { return found }
            }

            return nil
        }

        return find(roots)?.plainText
    }
}

public struct MarkupNode: Sendable {
    enum Payload: Sendable {
        case text(String)
        case raw(String)
        case lineBreak
        case element(tag: String, attributes: [Attribute])
    }

    let payload: Payload
    let children: [Self]
}

extension MarkupNode {
    public static func text(_ string: String) -> Self {
        .init(payload: .text(string), children: [])
    }

    public static func raw(_ html: String) -> Self {
        .init(payload: .raw(html), children: [])
    }

    public static let lineBreak: Self = .init(payload: .lineBreak, children: [])

    public static func element(_ tag: String, _ attributes: [String: String] = [:], _ children: [Self] = []) -> Self {
        .init(payload: .element(tag: tag, attributes: attributes.canonical), children: children)
    }

    public var html: String {
        Markup(roots: [self]).html
    }
}

struct Attribute: Sendable {
    let name: String
    let value: String
}

extension MarkupNode {
    var plainText: String {
        switch payload {
        case let .raw(string), let .text(string):
            string

        case .lineBreak:
            "\n"

        case let .element(tag, attributes):
            if tag == "img" {
                attributes.first { $0.name == "alt" }?.value ?? ""
            } else {
                children.plainText
            }
        }
    }

    var tag: String? {
        switch payload {
        case .lineBreak, .raw, .text:
            nil

        case let .element(tag, _):
            tag
        }
    }

    func attribute(_ name: String) -> String? {
        guard case let .element(_, attributes) = payload else { return nil }

        return attributes.first { $0.name == name }?.value
    }
}

extension [MarkupNode] {
    var plainText: String {
        map(\.plainText).joined()
    }
}

extension String {
    var trimmed: String {
        guard let start = firstIndex(where: { !$0.isWhitespace }),
              let end = lastIndex(where: { !$0.isWhitespace })
        else {
            return ""
        }

        return String(self[start ... end])
    }

    var chomped: String {
        var result = self
        while result.hasSuffix("\n") {
            result.removeLast()
        }

        return result
    }
}

extension [String: String] {
    fileprivate var canonical: [Attribute] {
        sorted { $0.key < $1.key }.map { Attribute(name: $0.key, value: $0.value) }
    }
}
