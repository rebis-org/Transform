extension Markup {
    public enum Context {
        case text
        case attribute
    }

    public var html: String {
        var output = ""
        Serializer.write(roots, into: &output)
        return output
    }

    public static func escape(_ value: String, in context: Context) -> String {
        Serializer.escaped(value, context)
    }
}

private enum Serializer {
    static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr",
    ]

    static let textEntities: [Unicode.Scalar: String] = [
        "&": "&amp;",
        "<": "&lt;",
        ">": "&gt;",
    ]

    static let attributeEntities: [Unicode.Scalar: String] = textEntities.merging([
        "\"": "&quot;",
        "\t": hex(0x09),
        "\n": hex(0x0A),
        "\r": hex(0x0D),
    ]) { entity, _ in entity }

    static func write(_ nodes: [MarkupNode], into out: inout String) {
        for node in nodes {
            write(node, into: &out)
        }
    }

    static func escaped(_ string: String, _ context: Markup.Context) -> String {
        var output = ""
        output.reserveCapacity(string.utf8.count)
        escape(string, context, into: &output)
        return output
    }

    static func escape(_ string: String, _ context: Markup.Context, into out: inout String) {
        let entities = switch context {
        case .text:
            textEntities

        case .attribute:
            attributeEntities
        }

        for scalar in string.unicodeScalars {
            if let entity = entities[scalar] {
                out += entity
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }

    static func hex(_ value: UInt32) -> String {
        "&#x" + String(value, radix: 16, uppercase: true) + ";"
    }

    static func hexEscaped(_ string: String) -> String {
        string.unicodeScalars.map { hex($0.value) }.joined()
    }

    private static func write(_ node: MarkupNode, into out: inout String) {
        switch node.payload {
        case let .text(text):
            escape(text, .text, into: &out)

        case let .raw(html):
            out += html

        case .lineBreak:
            out += "<br>"

        case let .element(tag, attributes):
            guard tag == "a", let address = node.attribute("href")?.mailtoAddress, !address.isEmpty else {
                element(tag, attributes, node.children, into: &out)
                return
            }

            let hidden = hexEscaped(address)
            let labelIsAddress = node.children.plainText == address || node.children.plainText == "mailto:\(address)"
            element(
                tag,
                attributes,
                labelIsAddress ? [.raw(hidden)] : node.children,
                replacing: ("href", "mailto:\(hidden)"),
                into: &out,
            )
        }
    }

    private static func element(
        _ tag: String,
        _ attributes: [Attribute],
        _ children: [MarkupNode],
        replacing replacement: (name: String, value: String)? = nil,
        into out: inout String,
    ) {
        out += "<" + tag
        for attribute in attributes {
            out += " " + attribute.name + "=\""
            if let replacement, attribute.name == replacement.name {
                out += replacement.value
            } else {
                escape(attribute.value, .attribute, into: &out)
            }

            out += "\""
        }

        out += ">"
        guard !void.contains(tag) else { return }

        write(children, into: &out)
        out += "</" + tag + ">"
    }
}

extension String {
    fileprivate var mailtoAddress: String? {
        if hasPrefix("mailto:") { String(dropFirst("mailto:".count)) } else { nil }
    }
}
