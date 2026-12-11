#if DEBUG
    import AppKit
    import AquaApp
    import Backend
    import Browser
    import Foundation
    import Home
    import Operations
    import Platform
    import Queue
    import Settings
    import Shared
    import Substrate
    import SwiftUI

    enum UITestSeeder {
        @MainActor
        static func apply(to model: AquaAppModel) {
            guard let state = UITestSeed.state() else { return }

            UITestSeed.seedCapabilities(model.capabilitiesLoaded)
            UITestSeed.configureSettings(model.settingsModel.settings)
            var transaction = Transaction(animation: .none)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                seed(state, into: model)
            }
        }

        @MainActor
        private static func seed(_ state: UITestState, into model: AquaAppModel) {
            switch state {
            case .browser:
                model.presentOperation(.browserExtension)
                model.browserExtension?.show(
                    url: fixtureURL(in: ProcessInfo.processInfo.arguments),
                    format: .zip,
                )

            case .workbench:
                model.home.restoreRecents([UITestSeed.seedFile(named: "TransformUITestSeed.zip")])

            case .create:
                model.openFileSystemURLs([UITestSeed.seedDirectory(named: "TransformUITestSeed")])

            case .unarchive:
                model.presentOperationModel(for: .unarchive)?.setSources([
                    UITestSeed.seedFile(named: "TransformUITestSeed.zip"),
                ])

            case .decompress:
                seedRouted(into: model)

            case .tasks:
                UITestSeed.seedSnapshots(model.taskCenter.track)

            case .settings:
                openSettings(arguments: ProcessInfo.processInfo.arguments)
            }
        }

        @MainActor
        private static func seedRouted(into model: AquaAppModel) {
            if let format = UITestSeed.singleFileFormat(browsable: false, decompressable: true) {
                model.openFileSystemURLs([UITestSeed.seedFile(named: "seed.\(format.preferredExtension)")])
            }
        }

        @MainActor
        private static func openSettings(arguments: [String]) {
            NSApp.activate()
            guard let delegate = NSApp.delegate as? AppDelegate else { return }

            delegate.workbench.showSettings()
            if let pane = pane(in: arguments) {
                delegate.model.settingsModel.selectPane(pane)
            }
            if let query = UITestSeed.settingArgument("Search") {
                delegate.model.settingsModel.setSearchQuery(query)
            }
            FireAndForget.onMain {
                try? await Task.sleep(for: .seconds(2))
                delegate.workbench.showSettings()
            }
        }

        private static func pane(in arguments: [String]) -> SettingsPane? {
            guard let index = arguments.firstIndex(of: "-TransformUITestPane") else { return nil }

            return arguments.dropFirst(arguments.index(after: index)).first.flatMap(SettingsPane.init(rawValue:))
        }

        private static func fixtureURL(in arguments: [String]) -> URL {
            guard let index = arguments.firstIndex(of: "-TransformUITestFixture"),
                  let path = arguments.dropFirst(arguments.index(after: index)).first
            else {
                return URL(filePath: "/tmp/fixture.zip", directoryHint: .notDirectory)
            }

            return URL(filePath: path, directoryHint: .notDirectory)
        }
    }
#endif
