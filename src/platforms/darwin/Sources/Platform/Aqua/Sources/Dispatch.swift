import AppKit
import AquaApp
import Backend
import Browser
import Operations
import Shared
import Substrate

extension Workbench {
    // swiftlint:disable:next cyclomatic_complexity
    func perform(_ command: WorkbenchCommand) {
        Log.shared.meters.counter("app.command.\(command.rawValue)").increment()
        Logs.emit(
            "app.command.dispatched",
            category: .app,
            level: .info,
            fields: ["command": .text(command.rawValue)],
        )
        switch command {
        case .archive:
            presentOperation(.archive)

        case .unarchive:
            presentOperation(.unarchive)

        case .compress:
            presentOperation(.compress)

        case .decompress:
            presentOperation(.decompress)

        case .browseArchive:
            browseArchive()

        case .mountInFinder:
            mountInFinder()

        case .settings:
            showSettings()

        case .close:
            closeHome()

        case .toggleToolbar:
            toggleToolbar()

        case .customizeToolbar:
            home?.window?.toolbar?.runCustomizationPalette(nil)

        case .runOperation:
            model.runCurrentOperation()

        case .cancelOperation:
            model.cancelCurrentOperation()

        case .toggleProgressHUD:
            model.progressHUDToggled()

        case .showViewOptions:
            showViewOptions()

        case .viewModeList:
            setViewMode(.list)

        case .viewModeIcon:
            setViewMode(.icon)

        case .viewModeColumn:
            setViewMode(.column)

        case .viewModeOutline:
            setViewMode(.outline)

        case .sortByName:
            setSort(.name)

        case .sortBySize:
            setSort(.size)

        case .sortByKind:
            setSort(.kind)

        case .sortByDate:
            setSort(.date)

        case .sortByCompressed:
            setSort(.compressed)

        case .sortAscending:
            setSortDirection(true)

        case .sortDescending:
            setSortDirection(false)

        case .toggleHiddenFiles:
            toggleHiddenFiles()

        case .togglePathBar:
            model.browserExtension?.togglePathBar()

        case .showHelp:
            showHelp()

        case .openGitHubDiscussions:
            openDiscussions()

        case .showMainWindow:
            showHome()

        case .verifyChecksum:
            showHome()
            model.presentChecksum()

        case .showLog:
            showLog()

        case .spotlight:
            presentSpotlight()
        }
    }

    func presentOperation(_ presentation: OperationPresentation) {
        showHome()
        model.presentOperation(presentation)
    }

    func browseArchive() {
        guard model.browserExtension?.state.archiveURL != nil else {
            presentArchiveChoice()
            return
        }

        presentOperation(.browserExtension)
    }

    func presentArchiveChoice() {
        showHome()
        document.routeOpenURLs(OpenPanelClientLive.chooseArchive())
    }

    func mountInFinder() {
        if let url = model.browserExtension?.state.archiveURL, url.isFileURL {
            model.mountArchive(url)
            return
        }
        showHome()
        guard let url = OpenPanelClientLive.chooseArchive().first(where: \.isFileURL) else { return }

        model.mountArchive(url)
    }

    func closeHome() {
        home?.window?.performClose(nil)
    }

    func toggleToolbar() {
        guard let toolbar = home?.window?.toolbar else { return }

        toolbar.isVisible.toggle()
        menuState.apply(AquaMenu(model: model, showsToolbar: toolbar.isVisible))
        toolbar.validateVisibleItems()
    }

    func setViewMode(_ mode: BrowserViewMode) {
        model.browserExtension?.setViewMode(mode)
    }

    func setSort(_ key: Sort.Key) {
        guard let browser = model.browserExtension else { return }

        browser.updateSort(key: key, ascending: browser.state.sortAscending)
    }

    func setSortDirection(_ ascending: Bool) {
        guard let browser = model.browserExtension else { return }

        browser.updateSort(key: browser.state.sortKey, ascending: ascending)
    }

    func toggleHiddenFiles() {
        guard let browser = model.browserExtension else { return }

        browser.setShowsHiddenFiles(!browser.state.showsHiddenFiles)
    }

    func openDiscussions() {
        guard let url = URL(string: "https://github.com/orgs/rebis-org/discussions") else { return }

        NSWorkspace.shared.open(url)
    }
}
