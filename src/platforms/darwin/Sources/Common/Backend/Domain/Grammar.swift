public import Foundation
import Macros

public indirect enum EntryQuery: Equatable, Sendable {
    case term(String)
    case pattern(String)
    case ext(Set<String>)
    case category(EntryType)
    case file
    case folder
    case size(EntryRange)
    case modified(EntryRange)
    case and([Self])
    case or([Self])
    case not(Self)

    public static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Self? {
        guard let tokens = Tokenizer.tokens(raw) else { return nil }

        var parser = Parser(tokens: tokens, now: now, calendar: calendar)
        return parser.parse()
    }
}

extension EntryQuery {
    @MemberwiseInit
    struct Plan: Sendable {
        indirect enum Node: Sendable {
            case term(Text)
            case pattern(Glob)
            case ext([Text])
            case category(EntryType)
            case file
            case folder
            case size(EntryRange)
            case modified(EntryRange)
            case and([Self])
            case or([Self])
            case not(Self)
        }

        struct Text: Sendable {
            let source: String
            let folded: [UInt8]

            init(_ source: String) {
                self.source = source
                folded = ASCII.folded(source)
            }
        }

        struct Glob: Sendable {
            let source: String
            let folded: [UInt8]

            init(_ source: String) {
                self.source = source
                var folded = ASCII.folded(source)
                folded.insert(0x2A, at: 0)
                folded.append(0x2A)
                self.folded = folded
            }
        }

        let node: Node
        let phrase: String?
    }

    static func plan(
        _ raw: String,
        now: Date = Date(),
        calendar: Calendar = .current,
    ) -> Plan? {
        guard let query = parse(raw, now: now, calendar: calendar) else { return nil }

        return plan(for: query)
    }

    static func plan(for query: EntryQuery) -> Plan {
        func node(_ query: EntryQuery) -> Plan.Node {
            switch query {
            case let .term(text):
                .term(Plan.Text(text))

            case let .pattern(text):
                .pattern(Plan.Glob(text))

            case let .ext(names):
                .ext(names.sorted().map { Plan.Text(".\($0)") })

            case let .category(types):
                .category(types)

            case .file:
                .file

            case .folder:
                .folder

            case let .size(range):
                .size(range)

            case let .modified(range):
                .modified(range)

            case let .and(nodes):
                .and(nodes.map(node))

            case let .or(nodes):
                .or(nodes.map(node))

            case let .not(inner):
                .not(node(inner))
            }
        }

        return Plan(node: node(query), phrase: phrase(for: query))
    }

    static func phrase(for query: EntryQuery) -> String? {
        switch query {
        case let .pattern(text), let .term(text):
            literalRun(text)

        case let .and(nodes):
            nodes.lazy.compactMap { phrase(for: $0) }.first

        default:
            nil
        }
    }

    private static func literalRun(_ text: String) -> String? {
        var longest = ""
        var current = ""
        for character in text {
            if character == "*" || character == "?" || character == "\"" {
                if current.count > longest.count { longest = current }
                current = ""
            } else {
                current.append(character)
            }
        }
        if current.count > longest.count { longest = current }

        return longest.count >= 3 ? longest : nil
    }
}

enum ASCII {
    static func fold(_ byte: UInt8) -> UInt8 {
        if byte >= 0x41, byte <= 0x5A { byte + 0x20 } else { byte }
    }

    static func folded(_ text: String) -> [UInt8] {
        text.utf8.map(fold)
    }
}

@MemberwiseInit
public struct EntryRange: Equatable, Sendable {
    public var lower: UInt64?
    public var lowerExclusive: Bool = false
    public var upper: UInt64?
    public var upperExclusive: Bool = false

    public var isUnbounded: Bool { lower == nil && upper == nil }

    public func contains(_ value: UInt64) -> Bool {
        if let lower {
            if lowerExclusive ? value <= lower : value < lower { return false }
        }
        if let upper {
            if upperExclusive ? value >= upper : value > upper { return false }
        }
        return true
    }
}

private enum Token: Equatable {
    case word(String)
    case phrase(String)
    case open
    case close
    case or
    case not
}

private enum Tokenizer {
    static func tokens(_ raw: String) -> [Token]? {
        var tokens: [Token] = []
        var word = ""
        var phrase: String?
        var quoted = false

        func flush() {
            guard !word.isEmpty else { return }

            tokens.append(.word(word))
            word = ""
        }

        for character in raw {
            if character == "\"" {
                flush()
                if quoted, let text = phrase {
                    tokens.append(.phrase(text))
                    phrase = nil
                }
                quoted.toggle()
                continue
            }
            if quoted {
                phrase = (phrase ?? "") + String(character)
                continue
            }
            switch character {
            case "(", ")":
                flush()
                tokens.append(character == "(" ? .open : .close)

            case "|":
                flush()
                tokens.append(.or)

            case "!":
                flush()
                tokens.append(.not)

            case " ", "\n", "\t":
                flush()

            default:
                word.append(character)
            }
        }
        guard !quoted else { return nil }

        if let text = phrase { tokens.append(.phrase(text)) }
        flush()
        return tokens
    }
}

@MemberwiseInit(access: "fileprivate")
private struct Parser {
    let tokens: [Token]
    let now: Date
    let calendar: Calendar
    var index: Int = 0

    mutating func parse() -> EntryQuery? {
        guard let query = parseExpression(), index == tokens.count else { return nil }

        return query
    }

    private mutating func parseExpression() -> EntryQuery? {
        var items: [EntryQuery] = []
        while index < tokens.count {
            switch tokens[index] {
            case .close, .or:
                return combine(items)

            default:
                guard let node = parseOr() else { return nil }

                items.append(node)
            }
        }
        return combine(items)
    }

    private mutating func parseOr() -> EntryQuery? {
        guard var left = parseUnary() else { return nil }

        while index < tokens.count, tokens[index] == .or {
            index += 1
            guard let right = parseUnary() else { return nil }

            left = if case let .or(items) = left {
                .or(items + [right])
            } else {
                .or([left, right])
            }
        }
        return left
    }

    private mutating func parseUnary() -> EntryQuery? {
        guard index < tokens.count else { return nil }

        switch tokens[index] {
        case .not:
            index += 1
            guard let operand = parseUnary() else { return nil }

            return .not(operand)

        case .open:
            index += 1
            guard let inner = parseExpression(), index < tokens.count, tokens[index] == .close else { return nil }

            index += 1
            return inner

        case let .word(text):
            index += 1
            return node(for: text)

        case let .phrase(text):
            index += 1
            return text.isEmpty ? nil : .term(text)

        case .close, .or:
            return nil
        }
    }

    private func node(for text: String) -> EntryQuery {
        guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else { return literal(text) }

        let name = text[..<colon].lowercased()
        let argument = String(text[text.index(after: colon)...])
        return filter(named: name, argument: argument) ?? literal(text)
    }

    private func filter(named name: String, argument: String) -> EntryQuery? {
        switch name {
        case "ext":
            let names = extensions(argument)
            return names.isEmpty ? nil : .ext(names)

        case "type":
            return category(argument)

        case "file":
            return argument.isEmpty ? .file : nil

        case "folder":
            return argument.isEmpty ? .folder : nil

        case "size":
            return size(argument).map(EntryQuery.size)

        case "datemodified", "dm":
            return date(argument).map(EntryQuery.modified)

        default:
            return nil
        }
    }

    private func category(_ argument: String) -> EntryQuery? {
        switch argument.lowercased() {
        case "file", "files":
            .file

        case "dir", "directories", "directory", "folder", "folders":
            .folder

        case let name:
            EntryType.named(name).map(EntryQuery.category)
        }
    }

    private func literal(_ text: String) -> EntryQuery {
        if text.contains("*") || text.contains("?") { .pattern(text) } else { .term(text) }
    }

    private func extensions(_ argument: String) -> Set<String> {
        Set(argument
            .components(separatedBy: CharacterSet(charactersIn: ";,"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
            .filter { !$0.isEmpty })
    }

    private func size(_ argument: String) -> EntryRange? {
        if let keyword = EntryQuery.sizeKeyword(argument) { return keyword }

        if argument.contains("..") {
            let parts = argument.components(separatedBy: "..")
            guard parts.count == 2,
                  let lower = EntryQuery.bytes(parts[0]),
                  let upper = EntryQuery.bytes(parts[1])
            else { return nil }

            return EntryRange(lower: lower, upper: upper)
        }
        return EntryQuery.bound(argument, scale: EntryQuery.bytes)
    }

    private func date(_ argument: String) -> EntryRange? {
        if let keyword = EntryQuery.dateKeyword(argument, now: now, calendar: calendar) { return keyword }

        if argument.contains("..") {
            let parts = argument.components(separatedBy: "..")
            guard parts.count == 2,
                  let lower = EntryQuery.instant(parts[0], calendar: calendar),
                  let upper = EntryQuery.instant(parts[1], calendar: calendar)
            else { return nil }

            return EntryRange(lower: lower, upper: upper)
        }
        return EntryQuery.bound(argument) { EntryQuery.instant($0, calendar: calendar) }
    }

    private func combine(_ items: [EntryQuery]) -> EntryQuery? {
        switch items.count {
        case 0:
            nil

        case 1:
            items[0]

        default:
            .and(items)
        }
    }
}

extension EntryQuery {
    static func bound(_ text: String, scale: (String) -> UInt64? = { UInt64($0) }) -> EntryRange? {
        let operators: [(prefix: String, make: (UInt64) -> EntryRange)] = [
            (">=", { EntryRange(lower: $0) }),
            ("<=", { EntryRange(upper: $0) }),
            (">", { EntryRange(lower: $0, lowerExclusive: true) }),
            ("<", { EntryRange(upper: $0, upperExclusive: true) }),
            ("=", { EntryRange(lower: $0, upper: $0) }),
        ]
        for candidate in operators where text.hasPrefix(candidate.prefix) {
            guard let value = scale(String(text.dropFirst(candidate.prefix.count))) else { return nil }

            return candidate.make(value)
        }
        guard let value = scale(text) else { return nil }

        return EntryRange(lower: value)
    }

    static func sizeKeyword(_ name: String) -> EntryRange? {
        switch name.lowercased() {
        case "empty":
            EntryRange(lower: 0, upper: 0)

        case "tiny":
            EntryRange(lower: 0, upper: 10_240)

        case "small":
            EntryRange(lower: 10_241, upper: 102_400)

        case "medium":
            EntryRange(lower: 102_401, upper: 1_048_576)

        case "large":
            EntryRange(lower: 1_048_577, upper: 16_777_216)

        case "huge":
            EntryRange(lower: 16_777_217, upper: 134_217_728)

        case "gigantic":
            EntryRange(lower: 134_217_729, upper: 1_073_741_824)

        case "giant":
            EntryRange(lower: 1_073_741_825)

        default:
            nil
        }
    }

    static func dateKeyword(_ name: String, now: Date, calendar: Calendar) -> EntryRange? {
        func dayStart(_ offset: Int) -> UInt64? {
            guard let start = calendar.dateInterval(of: .day, for: now)?.start,
                  let shifted = calendar.date(byAdding: .day, value: offset, to: start)
            else { return nil }

            return UInt64(max(0, shifted.timeIntervalSince1970))
        }

        func span(_ component: Calendar.Component, _ offset: Int) -> EntryRange? {
            guard let interval = calendar.dateInterval(of: component, for: now),
                  let start = calendar.date(byAdding: component, value: offset, to: interval.start),
                  let end = calendar.date(byAdding: component, value: offset, to: interval.end)
            else { return nil }

            return EntryRange(
                lower: UInt64(max(0, start.timeIntervalSince1970)),
                upper: UInt64(max(0, end.timeIntervalSince1970 - 1)),
            )
        }

        switch name.lowercased() {
        case "today":
            guard let start = dayStart(0), let tomorrow = dayStart(1) else { return nil }

            return EntryRange(lower: start, upper: tomorrow > 0 ? tomorrow - 1 : 0)

        case "yesterday":
            guard let start = dayStart(-1), let today = dayStart(0) else { return nil }

            return EntryRange(lower: start, upper: today > 0 ? today - 1 : 0)

        case "thisweek":
            return span(.weekOfYear, 0)

        case "lastweek":
            return span(.weekOfYear, -1)

        case "thismonth":
            return span(.month, 0)

        case "lastmonth":
            return span(.month, -1)

        case "thisyear":
            return span(.year, 0)

        case "lastyear":
            return span(.year, -1)

        case "pastweek":
            return rolling(days: 7, now: now)

        case "pastmonth":
            return rolling(days: 30, now: now)

        case "pastyear":
            return rolling(days: 365, now: now)

        default:
            return nil
        }
    }

    private static func rolling(days: Int, now: Date) -> EntryRange {
        let seconds = Double(days) * 86_400

        return EntryRange(lower: UInt64(max(0, now.timeIntervalSince1970 - seconds)))
    }

    static func bytes(_ text: String) -> UInt64? {
        let lowered = text.lowercased().trimmingCharacters(in: .whitespaces)
        let units: [(suffix: String, factor: Double)] = [
            ("kib", 1_024), ("kb", 1_000), ("k", 1_024),
            ("mib", 1_048_576), ("mb", 1_000_000), ("m", 1_048_576),
            ("gib", 1_073_741_824), ("gb", 1_000_000_000), ("g", 1_073_741_824),
            ("tib", 1_099_511_627_776), ("tb", 1_000_000_000_000), ("t", 1_099_511_627_776),
            ("pib", 1_125_899_906_842_624), ("pb", 1_000_000_000_000_000), ("p", 1_125_899_906_842_624),
            ("b", 1),
        ]
        for unit in units where lowered.hasSuffix(unit.suffix) {
            return scaled(String(lowered.dropLast(unit.suffix.count)), by: unit.factor)
        }
        return scaled(lowered, by: 1)
    }

    private static func scaled(_ text: String, by factor: Double) -> UInt64? {
        guard let value = decimal(text), value <= Double(UInt64.max) / factor else { return nil }

        return UInt64(exactly: (value * factor).rounded())
    }

    private static func decimal(_ text: String) -> Double? {
        var digits = 0
        var dots = 0
        for character in text {
            if character == "." {
                dots += 1
                guard dots == 1 else { return nil }
            } else if character.isASCII, character.isNumber {
                digits += 1
            } else {
                return nil
            }
        }
        guard digits > 0 else { return nil }

        return Double(text)
    }

    static func instant(_ text: String, calendar: Calendar) -> UInt64? {
        let normalized = text
            .trimmingCharacters(in: .whitespaces)
            .replacing("/", with: "-")
            .replacing(".", with: "-")
        let parts = normalized.split(separator: "-").map(String.init)
        guard parts.count == 3,
              let year = Int(parts[0]), (1 ... 9_999).contains(year),
              let month = Int(parts[1]), (1 ... 12).contains(month),
              let day = Int(parts[2]), (1 ... 31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }

        let read = calendar.dateComponents([.year, .month, .day], from: date)
        guard read.year == year, read.month == month, read.day == day else { return nil }

        return UInt64(max(0, date.timeIntervalSince1970))
    }
}
