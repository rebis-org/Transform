import AppKit
import Backend
import FinderSync
import Macros

enum Icon {
    static func archivebox(accessibilityDescription: String?) -> NSImage {
        NSImage(systemSymbolName: "archivebox", accessibilityDescription: accessibilityDescription) ?? NSImage()
    }
}

@Client
struct Badge: Sendable {
    var setBadgeImage: @MainActor @Sendable (NSImage, String, String) -> Void = { image, label, identifier in
        FIFinderSyncController.default().setBadgeImage(image, label: label, forBadgeIdentifier: identifier)
    }

    var setBadgeIdentifier: @Sendable (String, URL) -> Void = { badge, url in
        FIFinderSyncController.default().setBadgeIdentifier(badge, for: url)
    }

    @MainActor
    func configure() {
        let label = #localized("finder.badge.archive")
        let image = Icon.archivebox(accessibilityDescription: label)
        image.isTemplate = true
        image.size = NSSize(width: 16, height: 16)
        setBadgeImage(image, label, "archive")
    }

    func badgeIdentifier(for url: URL, isArchive: (URL) -> Bool) -> String {
        if isArchive(url) { "archive" } else { "" }
    }
}
