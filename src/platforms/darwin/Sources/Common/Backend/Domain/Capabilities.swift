public import Foundation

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

        return Self(
            formats: formats.map { capability in
                guard let paid = Self.paidWorkflows[capability.format] else { return capability }

                let freeWorkflows = capability.workflows.subtracting(paid)
                if freeWorkflows.isEmpty {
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
            },
            catalogProfiles: catalogProfiles,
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
