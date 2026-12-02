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

        return range(argument) { ByteSize.parse($0) }
    }

    private func date(_ argument: String) -> EntryRange? {
        if let keyword = EntryQuery.dateKeyword(argument, now: now, calendar: calendar) { return keyword }

        return range(argument) { EntryQuery.instant($0, calendar: calendar) }
    }

    private func range(_ argument: String, scale: (String) -> UInt64?) -> EntryRange? {
        guard argument.contains("..") else { return EntryQuery.bound(argument, scale: scale) }

        let parts = argument.components(separatedBy: "..")
        guard parts.count == 2, let lower = scale(parts[0]), let upper = scale(parts[1]) else { return nil }

        return EntryRange(lower: lower, upper: upper)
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

    private static let sizeKeywords: [(name: String, range: EntryRange)] = [
        ("empty", EntryRange(lower: 0, upper: 0)),
        ("tiny", EntryRange(lower: 0, upper: 10_240)),
        ("small", EntryRange(lower: 10_241, upper: 102_400)),
        ("medium", EntryRange(lower: 102_401, upper: 1_048_576)),
        ("large", EntryRange(lower: 1_048_577, upper: 16_777_216)),
        ("huge", EntryRange(lower: 16_777_217, upper: 134_217_728)),
        ("gigantic", EntryRange(lower: 134_217_729, upper: 1_073_741_824)),
        ("giant", EntryRange(lower: 1_073_741_825)),
    ]

    static func sizeKeyword(_ name: String) -> EntryRange? {
        sizeKeywords.first { $0.name == name.lowercased() }?.range
    }

    private enum DateSpan {
        case day(offset: Int)
        case component(Calendar.Component, offset: Int)
        case rolling(days: Int)
    }

    private static let dateSpans: [(name: String, span: DateSpan)] = [
        ("today", .day(offset: 0)),
        ("yesterday", .day(offset: -1)),
        ("thisweek", .component(.weekOfYear, offset: 0)),
        ("lastweek", .component(.weekOfYear, offset: -1)),
        ("thismonth", .component(.month, offset: 0)),
        ("lastmonth", .component(.month, offset: -1)),
        ("thisyear", .component(.year, offset: 0)),
        ("lastyear", .component(.year, offset: -1)),
        ("pastweek", .rolling(days: 7)),
        ("pastmonth", .rolling(days: 30)),
        ("pastyear", .rolling(days: 365)),
    ]

    static func dateKeyword(_ name: String, now: Date, calendar: Calendar) -> EntryRange? {
        guard let span = dateSpans.first(where: { $0.name == name.lowercased() })?.span else { return nil }

        switch span {
        case let .day(offset):
            return dayRange(offset, now: now, calendar: calendar)

        case let .component(component, offset):
            return range(of: component, offset: offset, now: now, calendar: calendar)

        case let .rolling(days):
            let seconds = Double(days) * 86_400
            return EntryRange(lower: UInt64(max(0, now.timeIntervalSince1970 - seconds)))
        }
    }

    private static func dayRange(_ offset: Int, now: Date, calendar: Calendar) -> EntryRange? {
        guard let start = dayStart(offset, now: now, calendar: calendar),
              let next = dayStart(offset + 1, now: now, calendar: calendar)
        else { return nil }

        return EntryRange(lower: start, upper: next > 0 ? next - 1 : 0)
    }

    private static func dayStart(_ offset: Int, now: Date, calendar: Calendar) -> UInt64? {
        guard let start = calendar.dateInterval(of: .day, for: now)?.start,
              let shifted = calendar.date(byAdding: .day, value: offset, to: start)
        else { return nil }

        return UInt64(max(0, shifted.timeIntervalSince1970))
    }

    private static func range(
        of component: Calendar.Component,
        offset: Int,
        now: Date,
        calendar: Calendar,
    ) -> EntryRange? {
        guard let interval = calendar.dateInterval(of: component, for: now),
              let start = calendar.date(byAdding: component, value: offset, to: interval.start),
              let end = calendar.date(byAdding: component, value: offset, to: interval.end)
        else { return nil }

        return EntryRange(
            lower: UInt64(max(0, start.timeIntervalSince1970)),
            upper: UInt64(max(0, end.timeIntervalSince1970 - 1)),
        )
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

enum ByteSize {
    enum Policy: Sendable {
        case si
        case binary
    }

    private struct Unit {
        let suffix: String
        let si: Double
        let binary: Double
    }

    private static let units = [
        Unit(suffix: "kib", si: 1_024, binary: 1_024),
        Unit(suffix: "kb", si: 1_000, binary: 1_024),
        Unit(suffix: "k", si: 1_024, binary: 1_024),
        Unit(suffix: "mib", si: 1_048_576, binary: 1_048_576),
        Unit(suffix: "mb", si: 1_000_000, binary: 1_048_576),
        Unit(suffix: "m", si: 1_048_576, binary: 1_048_576),
        Unit(suffix: "gib", si: 1_073_741_824, binary: 1_073_741_824),
        Unit(suffix: "gb", si: 1_000_000_000, binary: 1_073_741_824),
        Unit(suffix: "g", si: 1_073_741_824, binary: 1_073_741_824),
        Unit(suffix: "tib", si: 1_099_511_627_776, binary: 1_099_511_627_776),
        Unit(suffix: "tb", si: 1_000_000_000_000, binary: 1_099_511_627_776),
        Unit(suffix: "t", si: 1_099_511_627_776, binary: 1_099_511_627_776),
        Unit(suffix: "pib", si: 1_125_899_906_842_624, binary: 1_125_899_906_842_624),
        Unit(suffix: "pb", si: 1_000_000_000_000_000, binary: 1_125_899_906_842_624),
        Unit(suffix: "p", si: 1_125_899_906_842_624, binary: 1_125_899_906_842_624),
        Unit(suffix: "b", si: 1, binary: 1),
    ]

    static let binaryGuide = "Sizes: 1 KB = 1024 bytes, 1 MB = 1048576 bytes, 1 GB = 1073741824 bytes."

    static func parse(_ text: some StringProtocol, policy: Policy = .si) -> UInt64? {
        let lowered = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let unit = units.first(where: { lowered.hasSuffix($0.suffix) }) {
            return scaled(String(lowered.dropLast(unit.suffix.count)), by: policy == .si ? unit.si : unit.binary)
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
}
