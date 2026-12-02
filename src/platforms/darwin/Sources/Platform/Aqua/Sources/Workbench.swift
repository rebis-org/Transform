public import AppKit
import AquaApp
import Backend
import Browser
import Changelog
import Design
import Home
import Operations
import Platform
import Queue
import Shared
import Substrate
import SwiftUI

@MainActor
protocol MenuCommandTarget: AnyObject {
    var menuState: AquaMenuState { get }
    var settings: AppSettingsModel { get }
    var canShowMainWindow: Bool { get }

    func perform(_ command: WorkbenchCommand)
    func showCheatsheet()
    func showReleaseNotes()
}

@MainActor
final class Workbench: NSObject, MenuCommandTarget {
    let model: AquaAppModel
    let menuState: AquaMenuState
    let document: Document
    let alerts = AlertQueue()

    private(set) var home: HomeWindow?
    private var spotlight: AquaSpotlightController?
    var settingsWindow = WindowSlot<SettingsWindowController>()
    var logWindow = WindowSlot<ShellWindow>()
    var cheatsheetWindow = WindowSlot<ShellWindow>()
    var releaseNotesWindow = WindowSlot<ShellWindow>()
    var viewOptionsWindow = WindowSlot<ShellWindow>()
    private var observations: [ModelObservation] = []
    private var isDrainingTermination = false

    private lazy var mainMenu = MainMenu(target: self)
    private lazy var derived = makeDerived()

    init(document: Document) {
        AppSettingsModel.registerDefaults()
        let settings = AppSettingsModel()
        model = AquaAppModel(
            taskCenter: TaskCenter(settings: settings),
            appSettings: settings,
            clients: Clients(),
        )
        menuState = AquaMenuState(locale: Language.uiLocale)
        self.document = document
        super.init()
        document.onOpenURLs = { [weak self] urls in
            guard let self else { return }

            var transaction = Transaction(animation: .none)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.model.openFileSystemURLs(urls)
            }
        }
    }

    var settings: AppSettingsModel { model.appSettings }

    var canShowMainWindow: Bool {
        guard let window = home?.window else { return true }

        return window.isMiniaturized || !window.isVisible
    }

    func installMenu() {
        NSApp.mainMenu = mainMenu.makeMainMenu()
    }

    func start() {
        observations.append(observeModel { [weak self] in
            guard let self else { return }

            derived.apply(model)
        })
        observations.append(observeModel { [weak self] in
            guard let self, let error = model.home.state.errors.current else { return }

            alerts.present(error) { self.model.home.dismissError() }
        })
    }

    private func makeDerived() -> DerivedStateRegistry<AquaAppModel> {
        DerivedStateRegistry([
            DerivedState<AquaAppModel, AquaMenu>(
                stage: .menuSnapshot,
                read: { [weak self] model in
                    AquaMenu(model: model, showsToolbar: self?.showsToolbar ?? true)
                },
                apply: { [menuState] _, menu in menuState.apply(menu) },
            ).erased(),
            DerivedState<AquaAppModel, ShortcutSignature>(
                stage: .menuShortcuts,
                read: { ShortcutSignature($0.appSettings) },
                apply: { [weak self] _, _ in self?.mainMenu.refreshShortcuts() },
            ).erased(),
            DerivedState<AquaAppModel, Locale>(
                stage: .menuLocale,
                read: { $0.appSettings.appLanguage.locale },
                apply: { [weak self] _, locale in
                    guard let self else { return }

                    menuState.apply(locale: locale)
                    mainMenu.rebuild()
                },
            ).erased(),
            DerivedState<AquaAppModel, Int?>(
                stage: .dock,
                read: { DockProgressController.renderKey(for: $0.taskCenter.tasks.elements) },
                apply: { model, _ in DockProgressController.shared.update(for: model.taskCenter.tasks.elements) },
            ).erased(),
        ])
    }

    private var showsToolbar: Bool {
        guard let toolbar = home?.window?.toolbar else { return true }

        return toolbar.isVisible
    }

    func showHome() {
        if let home, home.window != nil {
            home.showAndActivate()
            return
        }

        let controller = HomeWindow(model: model, menuState: menuState) { [weak self] command in
            self?.perform(command)
        }
        controller.showAndActivate()
        home = controller
    }

    func presentSpotlight() {
        if let spotlight {
            spotlight.present()
            return
        }

        let controller = AquaSpotlightController(app: model) { [weak self] subject in
            self?.perform(subject)
        }
        spotlight = controller
        controller.present()
    }

    func present(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        showHome()
        document.routeOpenURLs(urls)
    }

    func receive(_ request: ActionExtensionRequest) {
        showHome()
        model.actionExtension(request)
    }

    func openQuickAction(_ url: URL) {
        Logs.emit(
            "app.quickAction.received",
            category: .app,
            level: .debug,
            fields: ["launchURL": .privateText(url.absoluteString)],
        )
        do {
            let request = try Transport.consumeRequest(from: url)
            Logs.emit(
                "app.quickAction.decoded",
                category: .app,
                level: .debug,
                fields: [
                    "action": .text(request.action.rawValue),
                    "pathCount": .integer(Int64(request.paths.count)),
                ],
            )
            model.actionExtension(request)
        } catch {
            Logs.emit(
                "app.quickAction.failed",
                category: .app,
                level: .error,
                message: failure("handle quick action request"),
                error: error,
            )
            alerts.presentLater(handoffError(error.localizedDescription))
        }
    }

    func presentHandoffFailure() {
        guard let reason = Transport.takeHandoffFailure() else { return }

        alerts.presentLater(handoffError(reason))
    }

    func handoffError(_ reason: String) -> OperationError {
        OperationError(title: #localized("handoff.error.failed"), message: reason)
    }

    func drainForTermination(_ reply: @escaping @MainActor () -> Void) {
        guard !isDrainingTermination else { return }

        isDrainingTermination = true
        model.taskCenter.cancelForTermination(onDrained: reply)
    }

    func perform(_ subject: SpotlightSubject) {
        switch subject {
        case let .command(command):
            perform(command)

        case let .archive(url):
            showHome()
            document.routeOpenURLs([url])

        case let .entry(path):
            showHome()
            guard let browser = model.browserExtension else { return }

            browser.navigate(to: path.split(separator: "/").dropLast().map(String.init))
            if let entry = browser.displayEntries.first(where: { $0.path == path }) {
                browser.select(entry)
            }
        }
    }

    func showHelp() {
        NSHelpManager.shared.openHelpAnchor("index", inBook: helpBookName)
    }

    private var helpBookName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleHelpBookName") as? String) ?? ""
    }
}

private struct ShortcutSignature: Hashable {
    let scheme: CommandKeyScheme
    let overrides: [String: String]

    @MainActor
    init(_ settings: AppSettingsModel) {
        scheme = settings.commandKeyScheme
        overrides = settings.commandShortcuts
    }
}
