import AppKit
import Backend
import Macros

@MainActor
@MemberwiseInit(access: "internal")
final class Services: NSObject {
    private let perform: @MainActor (ActionExtensionRequest) -> Void

    // periphery:ignore
    @objc func decompressHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func decompressTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func unarchiveHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func unarchiveTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func compressHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func compressTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func archiveHere(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    // periphery:ignore
    @objc func archiveTo(
        _ pasteboard: NSPasteboard,
        userData _: String?,
        error _: AutoreleasingUnsafeMutablePointer<NSString?>,
    ) {
        run(#function, pasteboard)
    }

    private func run(_ function: String, _ pasteboard: NSPasteboard) {
        guard let row = Self.row(named: function) else { return }

        let selection = Self.selection(on: pasteboard)
        guard !selection.isEmpty else { return }

        perform(Self.request(row, for: selection))
    }

    private static func row(named function: String) -> ActionMenuRow? {
        ActionMenu.row(named: function.prefix { $0 != "(" })
    }

    private static func selection(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true],
        ) as? [URL] ?? []
    }

    private static func request(_ row: ActionMenuRow, for selection: [URL]) -> ActionExtensionRequest {
        ActionExtensionRequest(
            action: row.action,
            fileURLs: selection,
            destination: row.asksForDestination ? nil : selection[0].deletingLastPathComponent(),
        )
    }
}
