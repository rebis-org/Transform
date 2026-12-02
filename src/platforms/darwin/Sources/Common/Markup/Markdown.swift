import Markdown

private typealias Syntax = any Markdown.Markup

extension Markup {
    public init(_ source: String) {
        roots = Builder.forest(Document(parsing: source, options: .disableSmartOpts))
    }
}

private struct Builder: MarkupVisitor {
    typealias Result = [MarkupNode]

    static func forest(_ markup: Syntax) -> [MarkupNode] {
        var builder = Self()
        var nodes: [MarkupNode] = []
        for child in markup.children {
            nodes += builder.visit(child)
        }

        return nodes
    }

    mutating func defaultVisit(_ markup: Syntax) -> [MarkupNode] {
        content(of: markup)
    }

    mutating func visitText(_ text: Text) -> [MarkupNode] {
        [.text(text.string)]
    }

    mutating func visitSoftBreak(_: SoftBreak) -> [MarkupNode] {
        [.text(" ")]
    }

    mutating func visitLineBreak(_: LineBreak) -> [MarkupNode] {
        [.lineBreak]
    }

    mutating func visitInlineCode(_ code: InlineCode) -> [MarkupNode] {
        [.element("code", [:], [.text(code.code)])]
    }

    mutating func visitCodeBlock(_ block: CodeBlock) -> [MarkupNode] {
        var attributes: [String: String] = [:]
        if let language = block.language, !language.isEmpty {
            attributes["class"] = "language-\(language)"
        }

        return [.element("pre", [:], [.element("code", attributes, [.text(block.code.chomped)])])]
    }

    mutating func visitHTMLBlock(_ block: HTMLBlock) -> [MarkupNode] {
        let html = block.rawHTML.trimmed

        return html.isEmpty ? [] : [.raw(html)]
    }

    mutating func visitInlineHTML(_ html: InlineHTML) -> [MarkupNode] {
        [.raw(html.rawHTML)]
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> [MarkupNode] {
        [.element("em", [:], content(of: emphasis))]
    }

    mutating func visitStrong(_ strong: Strong) -> [MarkupNode] {
        [.element("strong", [:], content(of: strong))]
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> [MarkupNode] {
        [.element("del", [:], content(of: strikethrough))]
    }

    mutating func visitLink(_ link: Link) -> [MarkupNode] {
        var attributes = ["href": link.destination ?? ""]
        if let title = link.title, !title.isEmpty {
            attributes["title"] = title
        }

        return [.element("a", attributes, content(of: link))]
    }

    mutating func visitImage(_ image: Image) -> [MarkupNode] {
        var attributes = ["src": image.source ?? "", "alt": content(of: image).plainText]
        if let title = image.title, !title.isEmpty {
            attributes["title"] = title
        }

        return [.element("img", attributes)]
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> [MarkupNode] {
        [.element("p", [:], content(of: paragraph))]
    }

    mutating func visitHeading(_ heading: Heading) -> [MarkupNode] {
        [.element("h\(heading.level)", [:], content(of: heading))]
    }

    mutating func visitBlockQuote(_ quote: BlockQuote) -> [MarkupNode] {
        [.element("blockquote", [:], content(of: quote))]
    }

    mutating func visitUnorderedList(_ list: UnorderedList) -> [MarkupNode] {
        [.element("ul", [:], content(of: list))]
    }

    mutating func visitOrderedList(_ list: OrderedList) -> [MarkupNode] {
        var attributes: [String: String] = [:]
        if list.startIndex != 1 {
            attributes["start"] = "\(list.startIndex)"
        }

        return [.element("ol", attributes, content(of: list))]
    }

    mutating func visitListItem(_ item: ListItem) -> [MarkupNode] {
        var content = content(of: item)
        if let checkbox = item.checkbox {
            var attributes = ["type": "checkbox", "disabled": ""]
            if checkbox == .checked {
                attributes["checked"] = ""
            }

            content.insert(.element("input", attributes), at: 0)
        }

        return [.element("li", [:], content)]
    }

    mutating func visitThematicBreak(_: ThematicBreak) -> [MarkupNode] {
        [.element("hr")]
    }

    mutating func visitTable(_ table: Table) -> [MarkupNode] {
        [.element("table", [:], content(of: table))]
    }

    mutating func visitTableHead(_ head: Table.Head) -> [MarkupNode] {
        [.element("thead", [:], [.element("tr", [:], content(of: head))])]
    }

    mutating func visitTableBody(_ body: Table.Body) -> [MarkupNode] {
        [.element("tbody", [:], content(of: body))]
    }

    mutating func visitTableRow(_ row: Table.Row) -> [MarkupNode] {
        [.element("tr", [:], content(of: row))]
    }

    mutating func visitTableCell(_ cell: Table.Cell) -> [MarkupNode] {
        var attributes: [String: String] = [:]
        if let alignment = alignment(of: cell) {
            attributes["align"] = alignment
        }

        return [.element(cell.parent is Table.Head ? "th" : "td", attributes, content(of: cell))]
    }

    private mutating func content(of markup: Syntax) -> [MarkupNode] {
        var nodes: [MarkupNode] = []
        for child in markup.children {
            nodes += visit(child)
        }

        return nodes
    }

    private func alignment(of cell: Table.Cell) -> String? {
        var ancestor = cell.parent
        while let current = ancestor, !(current is Table) {
            ancestor = current.parent
        }

        guard let table = ancestor as? Table,
              cell.indexInParent < table.columnAlignments.count,
              let alignment = table.columnAlignments[cell.indexInParent]
        else {
            return nil
        }

        return switch alignment {
        case .left:
            "left"

        case .center:
            "center"

        case .right:
            "right"
        }
    }
}
