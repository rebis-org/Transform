public import AppKit
import AquaApp
import Backend
import Home
import Mods
import Onboarding
import Platform
import Shared
import Substrate
import SwiftUI
import UserNotifications

@main
enum Entry {
    static func main() async {
        if CommandLine.arguments.contains("--mods-helper-smoke") {
            await exit(ModsSmoke.run())
        }

        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}

extension AppDelegate {
    func application(_: NSApplication, open urls: [URL]) {
        let decision = AquaLifecycleTransition.openings(urls, isQuickAction: Transport.canHandle)
        if case let .openings(quickActions, files, _) = decision {
            Logs.emit(
                "app.openURLs",
                category: .app,
                level: .debug,
                fields: [
                    "quickActions": .integer(Int64(quickActions.count)),
                    "files": .integer(Int64(files.count)),
                ],
            )
        }
        apply(decision)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(filePath: $0, directoryHint: .notDirectory) }
        let decision = AquaLifecycleTransition.openings(urls) { _ in false }
        Logs.emit(
            "app.openFiles",
            category: .app,
            level: .debug,
            fields: ["count": .integer(Int64(filenames.count))],
        )
        apply(decision)
        sender.reply(toOpenOrPrint: .success)
    }

    private func apply(_ decision: AquaLifecycleDecision) {
        switch decision {
        case let .openings(quickActions, files, presentsWorkbench):
            guard presentsWorkbench else { return }

            workbench.showHome()
            for url in quickActions {
                workbench.openQuickAction(url)
            }
            workbench.present(files)

        case let .launch(presentsWorkbench):
            if presentsWorkbench { workbench.showHome() }

        case .reopen:
            workbench.showHome()

        case .activation:
            model.home.loadRecents()

        case let .termination(drainsTasks):
            if drainsTasks {
                workbench.drainForTermination {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
    }

    @MainActor
    func notificationPresentationOptions() -> UNNotificationPresentationOptions {
        if NSApp.isActive { [] } else { [.banner, .sound] }
    }

    @MainActor
    func handleNotificationResponse(_ response: UNNotificationResponse) {
        guard let route = NotificationResponse(response) else { return }

        workbench.showHome()
        switch route.route {
        case .revealOutput:
            guard let url = route.outputURL else { return }

            NSWorkspace.shared.activateFileViewerSelecting([url])

        case .showTask:
            model.pendingTaskInspection = route.taskID
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let document = Document()
    lazy var workbench = Workbench(document: document)
    var model: AquaAppModel { workbench.model }

    private lazy var services = Services { [weak self] request in
        self?.workbench.receive(request)
    }

    private lazy var notificationBridge: NotificationDelegateBridge = {
        let delegate = NotificationDelegateBridge()
        delegate.willPresentHandler = { [weak self] completionHandler in
            completionHandler(self?.notificationPresentationOptions() ?? [])
        }
        delegate.didReceiveHandler = { [weak self] response, completionHandler in
            self?.handleNotificationResponse(response)
            completionHandler()
        }
        return delegate
    }()

    func applicationWillFinishLaunching(_: Notification) {
        Logs.emit("app.willFinishLaunching", category: .app, level: .debug)
        _ = AppIconController.shared
        NSWindow.allowsAutomaticWindowTabbing = false
        workbench.installMenu()
        NSApp.servicesProvider = services
        workbench.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logs.boot()
        CrashCollector.shared.recordLaunch()

        #if DEBUG
            if ProcessInfo.processInfo.environment["TRANSFORM_RESET_TIPS"] != nil {
                OnboardingTipConfiguration.resetDatastore()
            }
        #endif
        OnboardingTipConfiguration.configureForLaunch()

        EntryIndex.Router.shared.adopt(model.appSettings.entryIndexBackend)
        let rules = model.appSettings.exclusion.customRules
        FireAndForget.run { await EntryIndex.Router.shared.applyRules(rules) }

        let isDefaultLaunch = (notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool) ?? true
        #if DEBUG
            let testingWorkbenchOverride = UITestSeed.isActive && UITestSeed.state() != .settings
        #else
            let testingWorkbenchOverride = false
        #endif
        let decision = AquaLifecycleTransition.launch(
            showsWorkbenchAtLaunch: model.appSettings.showsWorkbenchWindowAtLaunch,
            testingOverride: testingWorkbenchOverride,
        )
        Logs.emit(
            "app.launchMode",
            category: .app,
            level: .debug,
            fields: [
                "default": .flag(isDefaultLaunch),
                "showsWorkbench": .flag(model.appSettings.showsWorkbenchWindowAtLaunch),
                "presentsWorkbench": .flag(decision.presentsWorkbench),
            ],
        )
        apply(decision)

        Transport.purgeStaleRequests()
        UNUserNotificationCenter.current().delegate = notificationBridge
        NotificationCategory.register()
        _ = NSHelpManager.shared.registerBooks(in: Bundle.main)
        model.onLaunch()
        workbench.presentHandoffFailure()

        #if DEBUG
            if UITestSeed.isActive {
                UITestSeeder.apply(to: model)
            }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        let allowsTermination = model.taskCenter.allowsTermination
        Logs.emit(
            "app.lastWindowClosed",
            category: .app,
            level: .debug,
            fields: ["allowsTermination": .flag(allowsTermination)],
        )
        return allowsTermination
    }

    func applicationWillTerminate(_: Notification) {
        MemoryRecorder.shared.markCleanExit()
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let allowsTermination = model.taskCenter.allowsTermination
        let decision = AquaLifecycleTransition.termination(allowsTermination: allowsTermination)
        Logs.emit(
            "app.terminate",
            category: .app,
            level: .debug,
            fields: [
                "allowsTermination": .flag(allowsTermination),
                "drainsTasks": .flag(decision.drainsTasks),
            ],
        )
        model.appSettings.teardown()
        Cache.run(model.appSettings.cache.value)
        apply(decision)
        return decision.drainsTasks ? .terminateLater : .terminateNow
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        let decision = AquaLifecycleTransition.reopen()
        Logs.emit("app.reopen", category: .app, level: .debug)
        apply(decision)
        return true
    }

    func applicationDidBecomeActive(_: Notification) {
        let decision = AquaLifecycleTransition.activation()
        Logs.emit("app.didBecomeActive", category: .app, level: .debug)
        model.appSettings.refreshFromCloud()
        apply(decision)
    }
}
