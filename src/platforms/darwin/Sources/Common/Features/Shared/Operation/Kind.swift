public import Backend
public import Foundation
import Macros

public enum OperationKind: String, Equatable, CaseIterable, Sendable {
    case archive = "archive"
    case unarchive = "unarchive"
    case compress = "compress"
    case decompress = "decompress"

    private struct Capability {
        let workflow: Workflow
        let detectsFormat: Bool
        let acceptsDirectories: Bool
        let maxSources: Int?
        let defaultFormat: Format?
    }

    private var capability: Capability {
        switch self {
        case .archive:
            Capability(workflow: .archive, detectsFormat: false, acceptsDirectories: true, maxSources: nil, defaultFormat: .zip)

        case .unarchive:
            Capability(workflow: .unarchive, detectsFormat: true, acceptsDirectories: false, maxSources: 1, defaultFormat: nil)

        case .compress:
            Capability(workflow: .compress, detectsFormat: false, acceptsDirectories: false, maxSources: 1, defaultFormat: .gzip)

        case .decompress:
            Capability(workflow: .decompress, detectsFormat: true, acceptsDirectories: false, maxSources: 1, defaultFormat: nil)
        }
    }

    public var workflow: Workflow {
        capability.workflow
    }

    public var detectsFormat: Bool {
        capability.detectsFormat
    }

    public var acceptsDirectories: Bool {
        capability.acceptsDirectories
    }

    public var maxSources: Int? {
        capability.maxSources
    }

    public var defaultFormat: Format? {
        capability.defaultFormat
    }

    public func limited(_ urls: [URL]) -> [URL] {
        maxSources.map { Array(urls.prefix($0)) } ?? urls
    }

    public func offeredFormats(in matrix: Capabilities) -> [Format] {
        Format.allCases.filter { matrix.supports(workflow, $0) }
    }
}

public enum OperationPresentation: String, Equatable, CaseIterable, Sendable, Identifiable {
    case archive = "archive"
    case unarchive = "unarchive"
    case compress = "compress"
    case decompress = "decompress"
    case browserExtension = "browserExtension"

    public var id: String {
        rawValue
    }

    public var operationKind: OperationKind? {
        OperationKind(rawValue: rawValue)
    }
}

extension OperationKind {
    @MemberwiseInit
    public struct Descriptor: Sendable {
        public let verb: String
        public let progressTitle: String
        public let missingSourceNotice: String
        public let unavailableNotice: String
        public let directoryRejectedNotice: String
        public let success: Success
    }

    @MemberwiseInit
    public struct Success: Sendable {
        public let defaultMessage: String
        public let formatKey: String
    }
}
