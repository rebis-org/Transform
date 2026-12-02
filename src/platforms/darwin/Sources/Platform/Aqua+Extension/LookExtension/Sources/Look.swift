import AppKit
import Backend
import Dx
import QuickLookUI
import UniformTypeIdentifiers

private struct Shape: Equatable {
    let viewMode: LookExtensionViewMode
    let timestampPrecision: TimestampPrecision
    let showsHiddenFiles: Bool
    let expansionDepth: Int
    let sortKey: Sort.Key
    let sortAscending: Bool
    let usesSystemTimestampFormat: Bool

    init(_ p: LookExtensionPreferences) {
        viewMode = p.viewMode
        timestampPrecision = p.timestampPrecision
        showsHiddenFiles = p.showsHiddenFiles
        expansionDepth = p.expansionDepth
        sortKey = p.sortKey
        sortAscending = p.sortAscending
        usesSystemTimestampFormat = p.usesSystemTimestampFormat
    }
}

// periphery:ignore
@MainActor
final class LookExtension: NSViewController, QLPreviewingController, NSFilePromiseProviderDelegate {
    private static let handouts = Handouts(
        directory: FileManager.default.temporaryDirectory
            .appending(path: "SelectedExtraction", directoryHint: .isDirectory),
        prefix: "",
        directoriesOnly: true,
    ) { TunablePreferences.shared.lookSelectedExtractionRetentionSeconds }

    private lazy var scrollView = NSScrollView()
    private lazy var buttonBar: NSStackView = {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return NSStackView(views: [unarchiveButton, unarchiveSelectedButton, statusLabel, spacer])
    }()

    private lazy var unarchiveButton = NSButton()
    private lazy var unarchiveSelectedButton = NSButton()
    private lazy var statusLabel = NSTextField(labelWithString: "")

    private var loaded: Preview?
    private var iconCache = Icons()
    private var drillingPaths: Set<String> = []
    private var loadGeneration = 0
    private var preferences = LookExtensionPreferences.shared
    private var shape = Shape(LookExtensionPreferences.shared)

    private let previewLoader = Loader()
    private let previewExtractor = Extractor()
    private let surface = Surface()

    private var doorbellObserver: Reloader?
    private var columnObservation: NoticeObservation?
    private var widthPersistTask: Task<Void, Never>?

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        installObservers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installObservers()
    }

    private func installObservers() {
        wireSurface()
        doorbellObserver = Reloader([.lookExtension]) { [weak self] in
            self?.applyPreferences()
        }
    }

    private func wireSurface() {
        surface.makeCellView = { [weak self] item, identifier, view in
            self?.makeCellView(for: item, identifier: identifier, in: view)
        }
        surface.pasteboardWriter = { [weak self] item in
            self?.pasteboardWriter(for: item.node)
        }
        surface.selectionDidChange = { [weak self] in
            self?.updateSelectionControls()
        }
        surface.shouldExpandItem = { [weak self] item in
            self?.shouldExpand(item.node) ?? true
        }
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 860, height: 520))
        view.wantsLayer = true
        configureButtonBar()
        configureLayout()
        columnObservation = Notices.observe(.columnDidResize) { [weak self] notice in
            self?.columnDidResize(notice)
        }
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (any Error?) -> Void) {
        ProcessDiagnostics.startForExtension()
        loadGeneration += 1
        let generation = loadGeneration
        loaded = nil
        drillingPaths.removeAll()
        FireAndForget.onMain(priority: .userInitiated) {
            do {
                try await self.loadPreview(of: url, generation: generation)
                handler(nil)
            } catch {
                self.showFailureStatus(error, generation: generation)
                handler(nil)
            }
        }
    }

    private func configureButtonBar() {
        unarchiveButton.bezelStyle = .accessoryBar
        unarchiveButton.isBordered = true
        unarchiveButton.image = NSImage(
            systemSymbolName: "square.and.arrow.down",
            accessibilityDescription: #localized("operation.unarchive"),
        )
        unarchiveButton.title = #localized("operation.unarchive")
        unarchiveButton.imagePosition = .imageLeading
        unarchiveButton.target = self
        unarchiveButton.action = #selector(extractTapped(_:))
        unarchiveButton.translatesAutoresizingMaskIntoConstraints = false

        unarchiveSelectedButton.bezelStyle = .accessoryBar
        unarchiveSelectedButton.isBordered = true
        unarchiveSelectedButton.image = NSImage(
            systemSymbolName: "square.and.arrow.down.on.square",
            accessibilityDescription: #localized("preview.unarchiveSelected"),
        ) ?? NSImage(
            systemSymbolName: "square.and.arrow.down",
            accessibilityDescription: #localized("preview.unarchiveSelected"),
        )
        unarchiveSelectedButton.title = #localized("preview.unarchiveSelected")
        unarchiveSelectedButton.imagePosition = .imageLeading
        unarchiveSelectedButton.target = self
        unarchiveSelectedButton.action = #selector(unarchiveSelectedTapped(_:))
        unarchiveSelectedButton.translatesAutoresizingMaskIntoConstraints = false
        unarchiveSelectedButton.isEnabled = false

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = .secondaryLabelColor

        buttonBar.orientation = .horizontal
        buttonBar.alignment = .centerY
        buttonBar.spacing = 12
        buttonBar.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        view.addSubview(buttonBar)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            buttonBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            buttonBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            buttonBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: buttonBar.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func loadPreview(of url: URL, generation: Int) async throws {
        Self.handouts.sweep()
        applyPreferences()
        let result = try await previewLoader.load(url: url, preferences: preferences)
        guard generation == loadGeneration else { return }

        loaded = result
        configureContentView()
        rebuildContent()
    }

    private func applyPreferences() {
        preferences = LookExtensionPreferences.shared
        unarchiveButton.isHidden = !preferences.showsUnarchiveButton
        unarchiveSelectedButton.isHidden = !preferences.showsUnarchiveSelectedButton

        let next = Shape(preferences)
        defer { shape = next }
        guard loaded != nil, shape != next else { return }

        configureContentView()
        rebuildContent()
    }

    private func configureContentView() {
        surface.install(
            mode: preferences.viewMode,
            columns: Column.columns(
                for: preferences.viewMode,
                precision: preferences.timestampPrecision,
            ),
            in: scrollView,
            preferences: preferences,
        )
    }

    private func rebuildContent() {
        guard let loaded else { return }

        let content = Projection.content(for: loaded, preferences: preferences)
        surface.setItems(content.items)
        if preferences.viewMode == .hierarchy {
            surface.expand(depth: preferences.expansionDepth)
        }
        statusLabel.stringValue = summaryText(for: content.summary)
        updateSelectionControls()
    }

    private func showFailureStatus(_ error: some Error, generation: Int) {
        guard generation == loadGeneration else { return }

        loaded = nil
        drillingPaths.removeAll()
        surface.setItems([])
        updateSelectionControls()
        statusLabel.stringValue = error.localizedDescription
        Logs.emit(
            "look.preview.failed",
            category: .extensions,
            level: .error,
            message: failure("prepare the preview"),
            error: error,
        )
    }

    @objc
    private func extractTapped(_: Any?) {
        guard let loaded else { return }

        let request = ActionExtensionRequest(
            action: .unarchive,
            fileURLs: [loaded.url],
            destination: loaded.url.deletingLastPathComponent(),
        )
        guard Handoff().perform(request, category: .extensions) else {
            statusLabel.stringValue = #localized("handoff.error.failed")
            return
        }
    }

    @objc
    private func unarchiveSelectedTapped(_: Any?) {
        guard let loaded else { return }

        let nodes = surface.selectedNodes()
        guard !nodes.isEmpty else { return }

        let destinationURL: URL
        do {
            destinationURL = try Self.handouts.makeURL()
        } catch {
            statusLabel.stringValue = error.localizedDescription
            return
        }
        let root = Extractor.Root(
            format: loaded.format,
            data: loaded.data,
            quarantine: loaded.quarantine,
        )

        FireAndForget.onMain(priority: .userInitiated) {
            do {
                try await self.previewExtractor.unarchive(
                    nodes: nodes,
                    to: destinationURL,
                    root: root,
                )
                if NSWorkspace.shared.open(destinationURL) {
                    Self.handouts.sweep()
                }
            } catch {
                Logs.emit(
                    "look.unarchive.failed",
                    category: .extensions,
                    level: .error,
                    message: failure("unarchive the selected entries"),
                    error: error,
                )
            }
        }
    }

    private func updateSelectionControls() {
        unarchiveSelectedButton.isEnabled = !surface.selectedNodes().isEmpty
    }

    private func dequeuedCell(in view: NSTableView) -> Cell {
        view.makeView(withIdentifier: Cell.reuseIdentifier, owner: self) as? Cell
            ?? Cell()
    }

    private func makeCellView(
        for item: Row,
        identifier: NSUserInterfaceItemIdentifier?,
        in view: NSTableView,
    ) -> NSView? {
        guard let raw = identifier?.rawValue,
              let column = Column(rawValue: raw)
        else { return nil }

        let cell = dequeuedCell(in: view)
        let icon = item.showsIcon(for: column)
            ? iconCache.icon(forPath: item.label, isDirectory: item.isDirectory)
            : nil
        cell.configure(
            text: item.text(for: column, preferences: preferences),
            icon: icon,
            isHidden: item.isHidden,
        )
        return cell
    }

    private func pasteboardWriter(for node: Node) -> any NSPasteboardWriting? {
        guard let loaded else { return nil }

        let provider = NSFilePromiseProvider(fileType: previewExtractor.pasteboardType(for: node), delegate: self)
        provider.userInfo = previewExtractor.filePromisePayload(
            for: node,
            rootFormat: loaded.format,
            rootData: loaded.data,
            quarantine: loaded.quarantine,
        )
        return provider
    }

    @discardableResult
    private func shouldExpand(_ node: Node) -> Bool {
        if !node.children.isEmpty { return true }
        guard node.isArchiveEntry, !drillingPaths.contains(node.path) else { return true }

        return !drillInto(node)
    }

    @discardableResult
    private func drillInto(_ node: Node) -> Bool {
        guard preferences.allowsNestedArchiveDrillDown,
              let loaded,
              let nestedFormat = node.fileFormat,
              !node.isDirectory,
              node.children.isEmpty,
              !drillingPaths.contains(node.path),
              let ordinal = node.ordinal
        else { return false }

        let containerFormat = node.containerArchiveFormat ?? loaded.format
        let source = node.containerArchiveData ?? loaded.data

        Log.shared.meters.counter("look.drill").increment()
        drillingPaths.insert(node.path)
        surface.reloadItem(node, reloadChildren: true)

        let generation = loadGeneration
        Tasks.detached("look.drill", priority: .userInitiated) { [
            source, containerFormat, ordinal, size = node.size,
            nestedFormat, drillDownFormats = preferences.drillDownFormats, node,
        ] in
            let result: Result<Node, any Error>
            do {
                let updatedNode = try Loader().loadNestedArchive(
                    node: node,
                    nestedFormat: nestedFormat,
                    container: Loader.Container(
                        format: containerFormat,
                        data: source,
                        ordinal: ordinal,
                        size: size,
                    ),
                    drillDownFormats: drillDownFormats,
                )
                result = .success(updatedNode)
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self, generation == loadGeneration else { return }

                drillingPaths.remove(node.path)
                switch result {
                case let .success(updatedNode):
                    surface.replace(updatedNode)
                    statusLabel.stringValue = summaryText(
                        for: Tree.summary(surface.items.map(\.node)),
                    )

                case let .failure(error):
                    surface.reloadItem(node, reloadChildren: false)
                    Logs.emit(
                        "look.drill.failed",
                        category: .extensions,
                        level: .error,
                        message: failure("drill into the nested archive"),
                        error: error,
                    )
                }
            }
        }
        return true
    }

    private func summaryText(for summary: Tree.Summary) -> String {
        let fileWord = summary.fileCount == 1
            ? #localized("preview.summary.file")
            : #localized("preview.summary.files")
        let folderWord = summary.folderCount == 1
            ? #localized("preview.summary.folder")
            : #localized("preview.summary.folders")
        let counts = Localization.listJoin([
            "\(summary.fileCount) \(fileWord)",
            "\(summary.folderCount) \(folderWord)",
        ])
        guard let totalSize = summary.totalSize, totalSize > 0 else { return counts }

        return Localization.listJoin([counts, Formatting.byteCount(totalSize)])
    }

    private func persistColumnWidths(of table: NSTableView) {
        var widths = preferences.columnWidths
        for column in table.tableColumns {
            widths[column.identifier.rawValue] = Double(column.width)
        }
        guard widths != preferences.columnWidths else { return }

        preferences.columnWidths = widths
        LookExtensionPreferences.recordColumnWidths(widths)
    }

    private func scheduleColumnWidthPersist(_ table: NSTableView) {
        widthPersistTask?.cancel()
        widthPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }

            persistColumnWidths(of: table)
        }
    }

    private func columnDidResize(_ notice: Notice) {
        guard let id = notice.objectID,
              let table = surface.activeTable,
              ObjectIdentifier(table) == id
        else { return }

        scheduleColumnWidthPersist(table)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType _: String) -> String {
        guard let payload = provider.userInfo as? Promise else {
            return #localized("preview.untitled")
        }

        return payload.name
    }

    func operationQueue(for _: NSFilePromiseProvider) -> OperationQueue {
        OperationQueue()
    }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider,
        writePromiseTo destination: URL,
        completionHandler: (any Error?) -> Void,
    ) {
        guard let payload = provider.userInfo as? Promise else {
            completionHandler(nil)
            return
        }

        do {
            try Extractor().writePromise(payload: payload, to: destination)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
