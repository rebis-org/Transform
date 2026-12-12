import AppKit
import Backend
import Dx
import FinderSync
import Foundation

final class FinderExtension: FIFinderSync {
    private static let classifier = Classifier()
    private static let badge = Badge()
    private static let menuBuilder = MenuBuilder()
    private static let handOffCapability = Handoff()

    // periphery:ignore
    private var doorbellObserver: Reloader?
    // periphery:ignore
    private var volumeObservations: [NoticeObservation] = []

    override init() {
        super.init()
        ProcessDiagnostics.startForExtension()
        Self.applyMonitoredDirectories()
        doorbellObserver = Reloader([.finderExtension]) {
            Self.applyMonitoredDirectories()
        }
        volumeObservations = [Notices.Kind.volumeDidMount, .volumeDidUnmount].map { kind in
            Notices.observe(kind) { _ in Self.applyMonitoredDirectories() }
        }
        FireAndForget.onMain {
            Self.badge.configure()
        }
        Logs.emit("finder.initialized", category: .extensions, level: .debug)
    }

    private static func applyMonitoredDirectories() {
        let configured = FinderExtensionPreferences.shared.monitoredDirectories.map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
        FIFinderSyncController.default().directoryURLs = configured.isEmpty
            ? observedRoots()
            : Set(configured)
    }

    private static func observedRoots() -> Set<URL> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots: Set<URL> = [
            home,
            URL(filePath: "/Users/\(ProcessInfo.processInfo.userName)", directoryHint: .isDirectory),
        ]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes],
        ) ?? []
        for volume in volumes where volume.isFileURL {
            let root = volume.standardizedFileURL
            if root.path != "/" {
                roots.insert(root)
            }
        }
        return roots
    }

    override func requestBadgeIdentifier(for url: URL) {
        Self.badge.setBadgeIdentifier(
            Self.badge.badgeIdentifier(for: url, isArchive: Self.classifier.isArchive),
            url,
        )
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let request = Request(menuKind: menuKind)
        performSelector(onMainThread: #selector(makeMenuOnMain(_:)), with: request, waitUntilDone: true)
        return request.result ?? NSMenu()
    }

    @MainActor
    @objc
    private func makeMenuOnMain(_ request: Request) {
        request.result = Self.makeMenu(for: request.menuKind)
    }

    @MainActor
    private static var cachedSelection: (urls: [URL], selection: Selection)?

    @MainActor
    private static func selection(for urls: [URL]) -> Selection {
        if let cachedSelection, cachedSelection.urls == urls {
            return cachedSelection.selection
        }

        let selection = Selection(urls: urls)
        cachedSelection = (urls, selection)
        return selection
    }

    @MainActor
    private static func makeMenu(for menuKind: FIMenuKind) -> NSMenu {
        let controller = FIFinderSyncController.default()
        let urls = controller.selectedItemURLs() ?? []
        let selection = Selection(urls: urls)
        cachedSelection = (urls, selection)
        return menuBuilder.menu(
            for: menuKind,
            selection: selection,
            root: controller.targetedURL() ?? FileManager.default.homeDirectoryForCurrentUser,
            target: FinderExtension.self,
        )
    }

    override var toolbarItemName: String {
        #localized("app.name")
    }

    override var toolbarItemToolTip: String {
        #localized("app.name")
    }

    override var toolbarItemImage: NSImage {
        Icon.archivebox(accessibilityDescription: nil)
    }

    @MainActor
    @objc
    static func handleMenuAction(_ sender: Any?) {
        guard let control = sender as? NSMenuItem else { return }

        handOff(tag: control.tag)
    }

    @MainActor
    private static func handOff(tag: Int) {
        defer { cachedSelection = nil }

        let controller = FIFinderSyncController.default()
        guard let selected = controller.selectedItemURLs(), !selected.isEmpty else { return }

        let menu = menuBuilder.model(
            selection: selection(for: selected),
            root: controller.targetedURL() ?? FileManager.default.homeDirectoryForCurrentUser,
        )
        guard let request = menu.request(forTag: tag) else { return }

        Logs.emit(
            "finder.handoff",
            category: .extensions,
            level: .debug,
            fields: [
                "action": .text(request.action.rawValue),
                "files": .integer(Int64(request.paths.count)),
            ],
        )
        _ = handOffCapability.perform(request, category: .extensions)
    }
}

private final class Request: NSObject {
    let menuKind: FIMenuKind
    var result: NSMenu?

    init(menuKind: FIMenuKind) {
        self.menuKind = menuKind
        super.init()
    }
}
