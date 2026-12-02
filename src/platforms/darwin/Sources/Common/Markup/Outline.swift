public struct Outline: Sendable {
    public var sections: [Section]

    public struct Section: Sendable {
        public var level: Int
        public var title: String
        public var entries: [Entry]
        public var subsections: [Self]
    }

    public struct Entry: Sendable {
        public var emphasis: String?
        public var detail: String?
    }
}

extension Markup {
    public var outline: Outline {
        var events: [Outline.Event] = []
        Outline.collect(roots, into: &events)
        var index = 0

        return Outline(sections: Outline.nest(events, &index, above: 0))
    }
}

extension Outline {
    enum Event {
        case heading(level: Int, title: String)
        case entry(Entry)
    }

    static func collect(_ nodes: [MarkupNode], into events: inout [Event]) {
        for node in nodes {
            if let level = level(of: node) {
                events.append(.heading(level: level, title: node.plainText))
            } else if node.tag == "li" {
                events.append(.entry(entry(of: node)))
            }

            collect(node.children, into: &events)
        }
    }

    static func nest(_ events: [Event], _ index: inout Int, above level: Int) -> [Section] {
        var sections: [Section] = []
        while index < events.count {
            guard case let .heading(headingLevel, title) = events[index] else {
                index += 1
                continue
            }
            guard headingLevel > level else { return sections }

            index += 1
            var section = Section(level: headingLevel, title: title, entries: [], subsections: [])
            while index < events.count, case let .entry(entry) = events[index] {
                section.entries.append(entry)
                index += 1
            }

            section.subsections = nest(events, &index, above: headingLevel)
            sections.append(section)
        }

        return sections
    }

    private static func entry(of item: MarkupNode) -> Entry {
        var emphasis: String?
        var detail = ""
        for paragraph in item.children where paragraph.tag == "p" {
            for inline in paragraph.children {
                if inline.tag == "strong" {
                    emphasis = inline.plainText
                } else {
                    detail += inline.plainText
                }
            }
        }

        let trimmed = detail.trimmed
        return Entry(emphasis: emphasis, detail: trimmed.isEmpty ? nil : trimmed)
    }

    private static func level(of node: MarkupNode) -> Int? {
        guard let tag = node.tag, tag.count == 2, tag.first == "h",
              let level = tag.last?.wholeNumberValue, (1 ... 6).contains(level)
        else {
            return nil
        }

        return level
    }
}
