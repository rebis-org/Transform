import AppKit
import Backend
import Macros

@MainActor
@MemberwiseInit(access: "internal")
final class Services: NSObject {
    private enum Name: String, CaseIterable {
        case decompressHere = "decompressHere"
        case decompressTo = "decompressTo"
        case unarchiveHere = "unarchiveHere"
        case unarchiveTo = "unarchiveTo"
        case compressHere = "compressHere"
        case compressTo = "compressTo"
        case archiveHere = "archiveHere"
        case archiveTo = "archiveTo"
    }

    private static let rows: [Name: ActionMenuRow] = Dictionary(
        uniqueKeysWithValues: Name.allCases.compactMap { name in
            ActionMenu.row(named: name.rawValue).map { (name, $0) }
        },
    )

    private let perform: @MainActor (ActionExtensionRequest) -> Void

    // periphery:ignore
    @objc func decompressHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .decompressHere)
    }

    // periphery:ignore
    @objc func decompressTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .decompressTo)
    }

    // periphery:ignore
    @objc func unarchiveHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .unarchiveHere)
    }

    // periphery:ignore
    @objc func unarchiveTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .unarchiveTo)
    }

    // periphery:ignore
    @objc func compressHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .compressHere)
    }

    // periphery:ignore
    @objc func compressTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .compressTo)
    }

    // periphery:ignore
    @objc func archiveHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .archiveHere)
    }

    // periphery:ignore
    @objc func archiveTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        receive(pasteboard, as: .archiveTo)
    }

    private func receive(_ pasteboard: NSPasteboard, as name: Name) {
        guard let row = Self.rows[name] else { return }

        let selection = Self.selection(on: pasteboard)
        guard !selection.isEmpty else { return }

        perform(ActionExtensionRequest(
            action: row.action,
            fileURLs: selection,
            destination: row.asksForDestination ? nil : selection[0].deletingLastPathComponent(),
        ))
    }

    private static func selection(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true],
        ) as? [URL] ?? []
    }
}
