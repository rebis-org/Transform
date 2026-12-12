import Backend
import Foundation
import Macros
import UniformTypeIdentifiers

enum Evidence: Sendable {
    case directory
    case plain
    case container(Format)
    case stream(Format)

    var format: Format? {
        switch self {
        case let .container(format), let .stream(format):
            format

        case .directory, .plain:
            nil
        }
    }

    var isArchive: Bool {
        format != nil
    }
}

struct Probe: Sendable {
    var isDirectory: @Sendable (URL) -> Bool
    var headerFormat: @Sendable (URL) -> Format?

    static let live = Self(
        isDirectory: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false },
        headerFormat: { HeaderReader().read($0).flatMap(Signature.format(from:)) },
    )

    func read(_ url: URL) -> Evidence {
        guard !isDirectory(url) else { return .directory }
        guard let format = Format(url: url) ?? headerFormat(url) else { return .plain }

        return format.isContainer ? .container(format) : .stream(format)
    }
}

@MemberwiseInit(access: "internal")
struct Classifier: Sendable {
    var probe: Probe = .live

    init(
        isDirectory: @escaping @Sendable (URL) -> Bool,
        header: @escaping @Sendable (URL) -> Format? = { _ in nil },
    ) {
        self.init(probe: Probe(isDirectory: isDirectory, headerFormat: header))
    }

    func isArchive(_ url: URL) -> Bool {
        probe.read(url).isArchive
    }
}

extension UTType {
    static func content(forFilename name: String) -> UTType {
        let ext = URL(filePath: name, directoryHint: .notDirectory).pathExtension.lowercased()
        return UTType(filenameExtension: ext) ?? .data
    }
}
