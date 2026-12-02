public import Foundation
internal import kernel
import Macros
import Substrate

private enum RuleLimits {
    static let patternLength = Int(KERNEL_EXCLUSION_MAX_PATTERN)
    static let ruleCount = Int(KERNEL_EXCLUSION_SET_MAX_RULES)
}

private struct KernelBox<Record: Sendable>: Sendable {
    private let storage: [Record]

    init(_ record: Record) {
        storage = [record]
    }

    @unsafe func withUnsafePointer<Result>(_ body: (UnsafePointer<Record>) -> Result) -> Result {
        storage.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                preconditionFailure("A one-element box always has storage.")
            }

            return unsafe body(base)
        }
    }
}

// GENERATED from src/common/pipeline/sources/rules/exclusions.pkl.

enum RulePresets {
    static let macOSRules: [Exclusions.Rule] = [
        Exclusions.Rule(name: "DS_Store files", pattern: #"(^|/)\.DS_Store$"#),
        Exclusions.Rule(name: "macOS resource-fork directory", pattern: #"^__MACOSX(/|$)"#),
        Exclusions.Rule(name: "AppleDouble directory", pattern: #"(^|/)\.AppleDouble(/|$)"#),
        Exclusions.Rule(name: "Spotlight index", pattern: #"(^|/)\.Spotlight-V100(/|$)"#),
        Exclusions.Rule(name: "Trash on volumes", pattern: #"(^|/)\.Trashes(/|$)"#),
        Exclusions.Rule(name: "FSEvents database", pattern: #"(^|/)\.fseventsd(/|$)"#),
        Exclusions.Rule(name: "Temporary items", pattern: #"(^|/)\.TemporaryItems(/|$)"#),
        Exclusions.Rule(name: "Document revisions", pattern: #"(^|/)\.DocumentRevisions-V100(/|$)"#),
        Exclusions.Rule(name: "APDisk metadata", pattern: #"(^|/)\.apdisk$"#),
        Exclusions.Rule(name: "Volume icon", pattern: #"(^|/)\.VolumeIcon\.icns$"#),
        Exclusions.Rule(name: "Custom folder icon", pattern: #"(^|/)Icon\r$"#),
    ]
}

public enum Rules {
    @MemberwiseInit
    public struct Rule: Codable, Sendable, Equatable, Identifiable {
        public enum Mode: String, Codable, Sendable, CaseIterable {
            case regex = "regex"
            case glob = "glob"
        }

        public enum Kind: String, Codable, Sendable, CaseIterable {
            case regex = "regex"
            case glob = "glob"
            case token = "token"

            public var mode: Mode? {
                switch self {
                case .regex:
                    .regex

                case .glob:
                    .glob

                case .token:
                    nil
                }
            }
        }

        public enum Target: String, Codable, Sendable, CaseIterable {
            case exclusion = "exclusion"
            case fileType = "fileType"
        }

        public var id: UUID = .init()
        public var name: String
        public var pattern: String
        public var kind: Kind = .regex
        public var target: Target = .exclusion
        public var category: EntryType?
        public var negation: Bool = false
        public var isEnabled: Bool = true
    }

    @MemberwiseInit
    public struct Atom: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID = .init()
        public var name: String
        public var pattern: String
        public var mode: Rule.Mode = .regex
        public var isEnabled: Bool = true
    }

    public enum AtomError: Error, LocalizedError, Sendable, Equatable {
        case unknownReference(String)
        case cyclicReference(String)
        case modeMismatch(String)
        case duplicateName(String)
        case tooManyAtoms
        case overlongExpansion

        public var errorDescription: String? {
            switch self {
            case let .unknownReference(name):
                LocalizationTable.format("exclusion.error.unknownAtom", name)

            case let .cyclicReference(name):
                LocalizationTable.format("exclusion.error.cyclicAtom", name)

            case let .modeMismatch(name):
                LocalizationTable.format("exclusion.error.atomModeMismatch", name)

            case let .duplicateName(name):
                LocalizationTable.format("exclusion.error.duplicateAtom", name)

            case .tooManyAtoms:
                LocalizationTable.string("exclusion.error.tooManyAtoms")

            case .overlongExpansion:
                LocalizationTable.string("exclusion.error.atomExpansionTooLong")
            }
        }
    }

    public static func expand(
        _ pattern: String,
        mode: Rule.Mode,
        atoms: [Atom],
    ) throws -> String {
        guard atoms.count <= RuleLimits.ruleCount else { throw AtomError.tooManyAtoms }

        var table: [String: Atom] = [:]
        for atom in atoms where atom.isEnabled {
            let key = atom.name.lowercased()
            guard table[key] == nil else { throw AtomError.duplicateName(atom.name) }

            table[key] = atom
        }

        var expansion = Expansion()
        try expand(pattern, mode: mode, table: table, into: &expansion)

        return expansion.text
    }

    private struct Expansion {
        var visiting: Set<String> = []
        var budget = RuleLimits.patternLength
        var text = ""
    }

    private static func expand(
        _ text: String,
        mode: Rule.Mode,
        table: [String: Atom],
        into expansion: inout Expansion,
    ) throws {
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            guard character == "$", next < text.endIndex, text[next] == "{" else {
                let cost = character.utf8.count
                guard expansion.budget >= cost else { throw AtomError.overlongExpansion }

                expansion.text.append(character)
                expansion.budget -= cost
                index = next
                continue
            }

            let nameStart = text.index(index, offsetBy: 2)
            guard let close = text[nameStart...].firstIndex(of: "}") else {
                throw AtomError.unknownReference(String(text[index...]))
            }

            let key = String(text[nameStart ..< close]).lowercased()
            guard let atom = table[key] else { throw AtomError.unknownReference(key) }
            guard atom.mode == mode else { throw AtomError.modeMismatch(atom.name) }
            guard expansion.visiting.insert(key).inserted else { throw AtomError.cyclicReference(key) }

            try expand(atom.pattern, mode: mode, table: table, into: &expansion)
            expansion.visiting.remove(key)
            index = text.index(after: close)
        }
    }
}

public enum PatternError: Error, LocalizedError, Sendable {
    case unsafeToken(String)
    case invalidPattern

    public var errorDescription: String? {
        switch self {
        case let .unsafeToken(token):
            LocalizationTable.format("exclusion.error.unsafeToken", token)

        case .invalidPattern:
            LocalizationTable.string("exclusion.error.invalidPattern")
        }
    }
}

public enum Exclusions {
    public typealias Rule = Rules.Rule

    public static let maxPatternLength = RuleLimits.patternLength

    @MemberwiseInit
    public struct Token: Codable, Sendable, Equatable, Identifiable {
        public var token: String
        public var isEnabled: Bool = true

        public var id: String { token }
    }

    @MemberwiseInit
    public struct TokenPolicy: Codable, Equatable, Sendable {
        public var usesDefaults: Bool = true
        public var defaults: [Token] = Self.builtInTokens

        public var effectiveTokens: [String] {
            if usesDefaults { defaults.filter(\.isEnabled).map(\.token) } else { [] }
        }

        public mutating func resetDefaults() {
            defaults = Self.builtInTokens
            usesDefaults = true
        }

        public static let builtInTokens: [Token] = [
            Token(token: "(.*.*"),
            Token(token: "(.+.*"),
            Token(token: "(.*.+"),
            Token(token: "(.+.+"),
            Token(token: "(a+)+"),
            Token(token: "(x+)+"),
            Token(token: "++"),
            Token(token: "**"),
        ]
    }

    @MemberwiseInit
    public struct Preferences: Codable, Equatable, Sendable {
        public var isMacOSMetadataExclusionEnabled: Bool = true
        public var defaultRules: [Rule] = Self.builtInMacOSRules
        public var customRules: [Rule] = []
        public var defaultAtoms: [Rules.Atom] = Self.builtInAtoms
        public var customAtoms: [Rules.Atom] = []

        public var effectiveAtoms: [Rules.Atom] {
            (defaultAtoms + customAtoms).filter(\.isEnabled)
        }

        public var effectiveRules: [Rule] {
            resolve(target: .exclusion, includeDefaults: isMacOSMetadataExclusionEnabled)
        }

        public var effectiveFileTypeRules: [Rule] {
            resolve(target: .fileType, includeDefaults: true)
        }

        private func resolve(target: Rule.Target, includeDefaults: Bool) -> [Rule] {
            let atoms = effectiveAtoms
            let source = includeDefaults ? defaultRules + customRules : customRules
            return source
                .filter { $0.isEnabled && $0.target == target && $0.kind != .token }
                .map { expanded($0, atoms: atoms) }
        }

        private func expanded(_ rule: Rule, atoms: [Rules.Atom]) -> Rule {
            guard let mode = rule.kind.mode, rule.pattern.contains("${"),
                  let text = try? Rules.expand(rule.pattern, mode: mode, atoms: atoms)
            else { return rule }

            var resolved = rule
            resolved.pattern = text
            return resolved
        }

        public mutating func resetDefaults() {
            defaultRules = Self.builtInMacOSRules
            isMacOSMetadataExclusionEnabled = true
        }

        public static let builtInMacOSRules: [Rule] = RulePresets.macOSRules

        public static let builtInAtoms: [Rules.Atom] = [
            Rules.Atom(name: "macOSMetadata", pattern: #"(^|/)\.DS_Store$"#, mode: .regex),
            Rules.Atom(name: "imageExtensions", pattern: #"\.(png|jpe?g|gif|heic|tiff?)$"#, mode: .regex),
            Rules.Atom(name: "pngFiles", pattern: "*.png", mode: .glob),
        ]
    }

    public static func warnings(rules: [Rule], policy: TokenPolicy) -> [String] {
        var seen = Set<String>()
        var tokens: [String] = []
        let custom = rules
            .filter { $0.isEnabled && $0.kind == .token && $0.target == .exclusion }
            .map(\.pattern)
        for token in policy.effectiveTokens + custom where seen.insert(token).inserted {
            tokens.append(token)
        }
        return tokens
    }

    public static func validate(
        _ pattern: String,
        kind: Rule.Kind = .regex,
        tokens: [String] = TokenPolicy.builtInTokens.filter(\.isEnabled).map(\.token),
        atoms: [Rules.Atom] = [],
    ) -> any Error? {
        if let token = tokens.first(where: { !$0.isEmpty && pattern.contains($0) }) {
            return PatternError.unsafeToken(token)
        }
        guard let mode = kind.mode else {
            return pattern.isEmpty ? PatternError.invalidPattern : nil
        }

        do {
            let expanded = try Rules.expand(pattern, mode: mode, atoms: atoms)
            _ = try program(for: expanded, mode: mode)
            return nil
        } catch {
            return error
        }
    }

    public enum Severity: String, Sendable {
        case advisory = "advisory"
        case warning = "warning"
        case blocking = "blocking"
    }

    public static func severity(of error: any Error) -> Severity {
        if error is Rules.AtomError { return .blocking }
        guard let patternError = error as? PatternError else { return .warning }

        return switch patternError {
        case .unsafeToken:
            .advisory

        case .invalidPattern:
            .blocking
        }
    }

    public static func evaluator(for rules: [Rule]) -> Evaluator {
        Evaluator(rules: rules)
    }

    static func program(for pattern: String, mode: Rule.Mode) throws -> kernel_exclusion_program {
        var program = kernel_exclusion_program()
        let status = unsafe pattern.withKernelSlice { slice in
            switch mode {
            case .regex:
                unsafe kernel_exclusion_compile_regex(slice, true, &program)

            case .glob:
                unsafe kernel_exclusion_compile_glob(slice, true, &program)
            }
        }
        guard status == KERNEL_STATUS_OK else {
            throw PatternError.invalidPattern
        }

        return program
    }

    public static func applying(_ draft: Rule, editingIndex: Int?, to rules: [Rule]) -> [Rule] {
        var updated = rules
        if let editingIndex, updated.indices.contains(editingIndex),
           updated[editingIndex].id == draft.id {
            updated[editingIndex] = draft
        } else if let existing = updated.firstIndex(where: { $0.id == draft.id }) {
            updated[existing] = draft
        } else {
            updated.append(draft)
        }
        return updated
    }
}

final class CompiledExclusionRule: Sendable {
    fileprivate let program: KernelBox<kernel_exclusion_program>
    let name: String
    let negation: Bool

    init(program: kernel_exclusion_program, name: String, negation: Bool) {
        self.program = KernelBox(program)
        self.name = name
        self.negation = negation
    }

    func matches(_ path: String) -> Bool {
        var matched = false
        let status = unsafe path.withKernelSlice { slice in
            unsafe program.withUnsafePointer { program in
                unsafe kernel_exclusion_matches(program, slice, &matched)
            }
        }

        return status == KERNEL_STATUS_OK && matched
    }
}

@MemberwiseInit(access: "private")
private final class Prefilter: Sendable {
    private let set: KernelBox<kernel_exclusion_set>

    static func build(rules: [CompiledExclusionRule]) -> Prefilter? {
        guard rules.count <= RuleLimits.ruleCount else { return nil }

        var storage = [kernel_exclusion_set()]
        let built = storage.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let set = buffer.baseAddress, unsafe kernel_exclusion_set_reset(set) == KERNEL_STATUS_OK else { return false }

            for rule in rules {
                let added = unsafe rule.program.withUnsafePointer { program in
                    unsafe kernel_exclusion_set_add(set, program)
                }
                guard added == KERNEL_STATUS_OK else { return false }
            }

            return unsafe kernel_exclusion_set_build(set) == KERNEL_STATUS_OK
        }
        return built ? Prefilter(set: KernelBox(storage[0])) : nil
    }

    func candidates(for path: String) -> UInt64? {
        var mask: UInt64 = 0
        let status = unsafe path.withKernelSlice { slice in
            unsafe set.withUnsafePointer { set in
                unsafe kernel_exclusion_set_candidates(set, slice, &mask)
            }
        }
        return status == KERNEL_STATUS_OK ? mask : nil
    }
}

extension Exclusions {
    @MemberwiseInit(access: "internal")
    public struct Decision: Sendable, Equatable {
        public let excluded: Bool
        public let winningRuleName: String?
    }

    public struct Evaluator: Sendable {
        private let rules: [CompiledExclusionRule]
        private let prefilter: Prefilter?

        init(rules: [Rule]) {
            self.rules = rules
                .filter { $0.isEnabled && $0.target == .exclusion }
                .compactMap { rule in
                    Self.compile(rule: rule).map {
                        CompiledExclusionRule(program: $0, name: rule.name, negation: rule.negation)
                    }
                }
            prefilter = Prefilter.build(rules: self.rules)
        }

        public func decide(path: String) -> Decision {
            let mask = prefilter?.candidates(for: path)

            for (slot, rule) in rules.enumerated().reversed() {
                if let mask, mask & (UInt64(1) << slot) == 0 { continue }

                if rule.matches(path) {
                    return Decision(excluded: !rule.negation, winningRuleName: rule.name)
                }
            }
            return Decision(excluded: false, winningRuleName: nil)
        }

        public func isExcluded(path: String) -> Bool {
            decide(path: path).excluded
        }

        private static func compile(rule: Rule) -> kernel_exclusion_program? {
            guard let mode = rule.kind.mode else { return nil }

            do {
                return try program(for: rule.pattern, mode: mode)
            } catch {
                Logs.emit(
                    "sandbox.exclusions.ruleRejected",
                    category: .sandbox,
                    level: .error,
                    message: failure("compile exclusion rule"),
                    fields: ["mode": .text(rule.kind.rawValue)],
                    error: error,
                )
                return nil
            }
        }
    }
}
