public import Foundation
internal import kernel
import Macros
import UniformTypeIdentifiers

public enum Constraint: String, Codable, Sendable {
    case utf8TextEntriesOnly = "utf8TextEntriesOnly"
}

public enum Disclosure: String, Codable, Sendable {
    case fullWorkflow = "fullWorkflow"
    case partialWorkflow = "partialWorkflow"
    case decodeOnly = "decodeOnly"
    case unsupported = "unsupported"
}

@MemberwiseInit
public struct FormatCapability: Codable, Equatable, Sendable {
    public var format: Format
    public var disclosure: Disclosure
    public var workflows: Set<Workflow>
    public var createConstraint: Constraint?
    public var notes: [String] = []
    public var gateNote: Capabilities.GateNote?

    func supports(_ workflow: Workflow) -> Bool {
        workflows.contains(workflow)
    }

    var primaryNote: String? {
        notes.first
    }
}

public struct Capabilities: Equatable, Sendable {
    public let formats: [FormatCapability]
    public let catalogProfiles: [CatalogProfile]
    private let index: [Format: FormatCapability]

    public init(formats: [FormatCapability], catalogProfiles: [CatalogProfile] = []) {
        self.formats = formats
        self.catalogProfiles = catalogProfiles
        index = Dictionary(formats.map { ($0.format, $0) }) { first, _ in first }
    }

    public subscript(format: Format) -> FormatCapability? {
        index[format]
    }

    public func supports(_ workflow: Workflow, _ format: Format) -> Bool {
        self[format]?.supports(workflow) == true
    }

    public func gate(_ workflow: Workflow, _ format: Format) -> GateReason? {
        guard let capability = self[format] else { return .unsupportedFormat }
        guard !capability.supports(workflow) else { return nil }

        if let gateNote = capability.gateNote {
            return .note(gateNote.text)
        }
        if format.isContainer == workflow.isSingleFile {
            return .singleFileWorkflow(workflow)
        }
        if let note = capability.primaryNote {
            return .note(note)
        }
        return .unsupportedFormat
    }

    public func route(for format: Format, url: URL) -> Route? {
        guard let capability = self[format] else { return nil }

        if capability.supports(.browseArchive) {
            return .archive(format, url)
        }
        if capability.supports(.decompress) {
            return .payload(format, url)
        }
        return .unsupported(format, url, reason: refusal(for: capability))
    }

    private func refusal(for capability: FormatCapability) -> GateReason {
        (capability.gateNote?.text ?? capability.primaryNote).map(GateReason.note) ?? .unsupportedFormat
    }

    public static let paidWorkflows: [Format: Set<Workflow>] = [
        .rar: [.browseArchive, .unarchive],
        .sevenZip: [.archive, .browseArchive, .unarchive],
    ]

    public func gatingPaidFormats(isPaid: Bool) -> Self {
        guard !isPaid else { return self }

        return Self(formats: formats.map(Self.gatePaid), catalogProfiles: catalogProfiles)
    }

    private static func gatePaid(_ capability: FormatCapability) -> FormatCapability {
        guard let paid = paidWorkflows[capability.format] else { return capability }

        let freeWorkflows = capability.workflows.subtracting(paid)
        guard !freeWorkflows.isEmpty else {
            return FormatCapability(
                format: capability.format,
                disclosure: .unsupported,
                workflows: [],
                notes: capability.notes,
                gateNote: .paidFormat,
            )
        }

        return FormatCapability(
            format: capability.format,
            disclosure: capability.disclosure,
            workflows: freeWorkflows,
            createConstraint: freeWorkflows.contains(.archive) ? capability.createConstraint : nil,
            notes: capability.notes,
            gateNote: .paidPartial,
        )
    }

    public enum Route: Equatable, Sendable {
        case archive(Format, URL)
        case payload(Format, URL)
        case unsupported(Format, URL, reason: GateReason)
    }

    public enum GateReason: Equatable, Sendable {
        case unsupportedFormat
        case singleFileWorkflow(Workflow)
        case note(String)
    }

    public enum GateNote: String, Codable, Sendable {
        case paidFormat = "capabilities.paidFormat"
        case paidPartial = "capabilities.paidPartial"

        var text: String {
            Localization.string(rawValue)
        }
    }
}

extension Format {
    static func detected(name: String) -> Self? {
        let undetected = UInt8(KERNEL_NAME_KIND_NONE)
        var kind: kernel_name_kind = undetected
        let status = unsafe name.withKernelSlice { slice in
            unsafe kernel_name_kind_detect(slice, &kind)
        }
        guard status == KERNEL_STATUS_OK, kind != undetected else { return nil }

        let wireName = unsafe String(cString: kernel_name_kind_wire_name(kind))
        return Format(rawValue: wireName)
    }

    public var listingReportsEntryEncryption: Bool {
        self == .zip || self == .rar
    }
}

@MemberwiseInit
public struct EntryType: OptionSet, Hashable, Sendable {
    public let rawValue: UInt16

    public static let image = Self(rawValue: 1 << 0)
    public static let movie = Self(rawValue: 1 << 1)
    public static let audio = Self(rawValue: 1 << 2)
    public static let text = Self(rawValue: 1 << 3)
    public static let code = Self(rawValue: 1 << 4)
    public static let archive = Self(rawValue: 1 << 5)
    public static let spreadsheet = Self(rawValue: 1 << 6)
    public static let presentation = Self(rawValue: 1 << 7)
    public static let pdf = Self(rawValue: 1 << 8)
    public static let application = Self(rawValue: 1 << 9)
    public static let font = Self(rawValue: 1 << 10)
    public static let document = Self(rawValue: 1 << 11)

    static let every = descriptors.reduce(into: Self([])) { $0.formUnion($1.type) }

    public static let selectable = descriptors.map(\.type)
}

extension EntryType {
    @MemberwiseInit(access: "fileprivate")
    private struct Descriptor {
        let type: EntryType
        let nameKey: String
        let words: [String]
        let conformances: [UTType]
    }

    private static let descriptors: [Descriptor] = [
        Descriptor(
            type: .image,
            nameKey: "settings.fileType.image",
            words: ["image", "images", "photo", "photos", "picture", "pictures"],
            conformances: [.image],
        ),
        Descriptor(
            type: .movie,
            nameKey: "settings.fileType.movie",
            words: ["movie", "movies", "video", "videos"],
            conformances: [.movie],
        ),
        Descriptor(
            type: .audio,
            nameKey: "settings.fileType.audio",
            words: ["audio", "audios", "music", "song", "songs"],
            conformances: [.audio],
        ),
        Descriptor(
            type: .text,
            nameKey: "settings.fileType.text",
            words: ["text", "texts"],
            conformances: [.text],
        ),
        Descriptor(
            type: .code,
            nameKey: "settings.fileType.code",
            words: ["code", "dev", "source"],
            conformances: [.sourceCode],
        ),
        Descriptor(
            type: .archive,
            nameKey: "settings.fileType.archive",
            words: ["archive", "archives", "compressed", "zip"],
            conformances: [.archive],
        ),
        Descriptor(
            type: .spreadsheet,
            nameKey: "settings.fileType.spreadsheet",
            words: ["excel", "sheet", "sheets", "spreadsheet", "spreadsheets", "xls"],
            conformances: [.spreadsheet],
        ),
        Descriptor(
            type: .presentation,
            nameKey: "settings.fileType.presentation",
            words: ["keynote", "ppt", "presentation", "presentations", "slides"],
            conformances: [.presentation],
        ),
        Descriptor(
            type: .pdf,
            nameKey: "settings.fileType.pdf",
            words: ["pdf"],
            conformances: [.pdf],
        ),
        Descriptor(
            type: .application,
            nameKey: "settings.fileType.application",
            words: [
                "app", "application", "applications", "apps", "exe", "exec", "executable",
                "executables", "program", "programs",
            ],
            conformances: [.application, .executable],
        ),
        Descriptor(
            type: .font,
            nameKey: "settings.fileType.font",
            words: ["font", "fonts"],
            conformances: [.font],
        ),
        Descriptor(
            type: .document,
            nameKey: "settings.fileType.document",
            words: ["doc", "docs", "document", "documents", "office"],
            conformances: [],
        ),
    ]

    private static let namedByWord: [String: Self] = descriptors.reduce(into: [:]) { words, descriptor in
        for word in descriptor.words {
            words[word] = descriptor.type
        }
    }

    private static let nameKeys: [Self: String] = descriptors.reduce(into: [:]) { keys, descriptor in
        keys[descriptor.type] = descriptor.nameKey
    }

    static func named(_ name: String) -> EntryType? {
        namedByWord[name]
    }

    public var nameKey: String? {
        Self.nameKeys[self]
    }
}

extension EntryType: Codable {
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UInt16.self) & Self.every.rawValue
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

extension EntryType {
    public struct Classifier: Sendable {
        @MemberwiseInit(access: "fileprivate")
        private struct CompiledRule: Sendable {
            let matcher: CompiledExclusionRule
            let category: EntryType
            let adds: Bool
        }

        public static let system = Self(rules: [])

        private let rules: [CompiledRule]

        public init(rules: [Rules.Rule]) {
            self.rules = rules
                .filter { $0.isEnabled && $0.target == .fileType }
                .compactMap { rule in
                    guard let category = rule.category?.intersection(.every), !category.isEmpty, !rule.pattern.isEmpty, let mode = rule.kind.mode else {
                        return nil
                    }

                    do {
                        let program = try Exclusions.program(for: rule.pattern, mode: mode)
                        return CompiledRule(
                            matcher: CompiledExclusionRule(
                                program: program,
                                name: rule.name,
                                negation: false,
                            ),
                            category: category,
                            adds: !rule.negation,
                        )
                    } catch {
                        Logs.emit(
                            "index.typeRule.rejected",
                            category: .app,
                            level: .notice,
                            message: "A file-type rule was rejected, so it classifies nothing",
                            fields: ["mode": .text(rule.kind.rawValue)],
                            error: error,
                        )
                        return nil
                    }
                }
        }

        public func categories(of name: String, isDirectory: Bool = false) -> EntryType {
            guard !isDirectory else { return [] }

            var types = EntryType.declared(name)
            for rule in rules where rule.matcher.matches(name) {
                if rule.adds {
                    types.insert(rule.category)
                } else {
                    types.remove(rule.category)
                }
            }
            return types
        }
    }
}

extension EntryType {
    static func declared(_ name: String) -> EntryType {
        guard let suffix = suffix(of: name), let type = UTType(filenameExtension: suffix) else { return [] }

        return categories(of: type)
    }

    private static func categories(of type: UTType) -> EntryType {
        var types = descriptors.reduce(into: Self([])) { categories, descriptor in
            guard descriptor.conformances.contains(where: { type.conforms(to: $0) }) else { return }

            categories.formUnion(descriptor.type)
        }
        if type.conforms(to: .compositeContent)
            || types.contains(.pdf)
            || (types.contains(.text) && !types.contains(.code)) {
            types.insert(.document)
        }
        return types
    }

    private static func suffix(of name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }

        let suffix = name[name.index(after: dot)...].lowercased()
        return suffix.isEmpty ? nil : suffix
    }
}
