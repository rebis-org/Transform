package import Backend
package import Browser
package import Foundation
package import Home
package import Operations
package import Shared
package import SwiftUI

@MainActor
package protocol OperationSlotHost: AnyObject {
    var archive: OperationModel? { get set }
    var unarchive: OperationModel? { get set }
    var compress: OperationModel? { get set }
    var decompress: OperationModel? { get set }
    var browser: BrowserModel? { get set }
    var appSettings: AppSettingsModel { get }
    var taskCenter: TaskCenter { get }
    var home: HomeModel { get }
    var panel: PanelClient { get }
    var archiveBackend: ArchiveBackendClient { get }
    var mods: ModsClient { get }

    var modsPane: (@MainActor () -> AnyView)? { get }
    var folderAccess: FolderAccessClient { get }
    var volumeCapacity: VolumeCapacityClient { get }
    var uuid: UUIDClient { get }
    var sheetScheduler: OperationSheetScheduler { get }

    func dismissOperation(_ kind: OperationKind)
}

@MainActor
package func standardOperationSlots<Host: OperationSlotHost>() -> [OperationSlot<Host>] {
    [
        .init(kind: .archive, keyPath: \.archive),
        .init(kind: .unarchive, keyPath: \.unarchive),
        .init(kind: .compress, keyPath: \.compress),
        .init(kind: .decompress, keyPath: \.decompress),
    ]
}

extension OperationSlotHost {
    package func dismissOperation(_ kind: OperationKind) {
        clearOperationSlot(kind)
    }

    package func clearOperationSlot(_ kind: OperationKind) {
        let slots: [OperationSlot<Self>] = standardOperationSlots()
        for slot in slots where slot.kind == kind {
            let hadModel = slot.get(self) != nil
            slot.get(self)?.rememberSelection()
            slot.set(self, nil)
            if hadModel {
                Logs.emit(
                    "sheet.dismissed",
                    category: .app,
                    level: .debug,
                    fields: ["surface": .text(kind.rawValue)],
                )
            }
        }
    }

    package func operationTerminated(_ kind: OperationKind, taskID: TaskID, outcome: OperationOutcome) {
        sheetScheduler.terminate(kind, taskID: taskID, outcome: outcome) { [weak self] kind, taskID in
            guard let self,
                  let model = standardOperationSlots().first(where: { $0.kind == kind })?.get(self),
                  model.activeTaskID == taskID
            else { return }

            dismissOperation(kind)
        }
    }

    package func syncSheetsWithAggregate(onFirstCompletion: ((OperationKind, TaskID, URL) -> Void)? = nil) {
        sheetScheduler.syncSheets(
            slots: standardOperationSlots().map { OperationSheetScheduler.Slot(kind: $0.kind, model: $0.get(self)) },
            tasks: taskCenter.tasks,
            onTerminal: { [weak self] kind, taskID, outcome in
                self?.operationTerminated(kind, taskID: taskID, outcome: outcome)
            },
            onFirstCompletion: onFirstCompletion,
        )
    }

    package func applyCapabilities(_ matrix: Capabilities) {
        home.updateCapabilities(matrix)
        OperationSlots.applyCapabilities(matrix, to: self, slots: standardOperationSlots())
    }

    package func makeOperationModel(kind: OperationKind) -> OperationModel {
        OperationSlots.makeModel(
            kind: kind,
            capabilities: home.state.capabilities,
            onDismiss: { [weak self] in self?.dismissOperation($0) },
            environment: OperationEnvironment(
                settings: appSettings,
                taskCenter: taskCenter,
                panel: panel,
                mods: mods,
                folderAccess: folderAccess,
                volumeCapacity: volumeCapacity,
                archiveBackend: archiveBackend,
                uuid: uuid,
            ),
        )
    }

    package var modsPane: (@MainActor () -> AnyView)? { nil }

    package func makeBrowserModel() -> BrowserModel {
        let model = BrowserModel(settings: appSettings, archiveBackend: archiveBackend, mods: mods)
        model.onDismissRequest = { [weak self] in
            self?.browser = nil
            Logs.emit(
                "sheet.dismissed",
                category: .app,
                level: .debug,
                fields: ["surface": .text("browser")],
            )
        }
        model.modsPane = modsPane
        return model
    }

    @discardableResult
    package func presentOperationModel(for kind: OperationKind) -> OperationModel? {
        let slots: [OperationSlot<Self>] = standardOperationSlots()
        guard let slot = slots.first(where: { $0.kind == kind }) else {
            Logs.emit(
                "sheet.refused",
                category: .app,
                level: .debug,
                fields: ["surface": .text(kind.rawValue), "reason": .text("unavailable")],
            )
            return nil
        }
        guard slot.get(self)?.isRunning != true else {
            Logs.emit(
                "sheet.refused",
                category: .app,
                level: .debug,
                fields: ["surface": .text(kind.rawValue), "reason": .text("running")],
            )
            return nil
        }

        let model = makeOperationModel(kind: kind)
        slot.set(self, model)
        Logs.emit(
            "sheet.presented",
            category: .app,
            level: .debug,
            fields: ["surface": .text(kind.rawValue)],
        )
        return model
    }

    package func presentBrowserModel() {
        guard browser == nil else {
            Logs.emit(
                "sheet.refused",
                category: .app,
                level: .debug,
                fields: ["surface": .text("browser"), "reason": .text("presented")],
            )
            return
        }

        browser = makeBrowserModel()
        Logs.emit(
            "sheet.presented",
            category: .app,
            level: .debug,
            fields: ["surface": .text("browser")],
        )
    }

    package func routeDocument(_ route: Capabilities.Route?) {
        guard let route else { return }

        switch route {
        case let .archive(format, url):
            let browser = makeBrowserModel()
            self.browser = browser
            browser.show(url: url, format: format)

        case let .payload(_, url):
            presentOperationModel(for: .decompress)?.setSources([url])

        case let .unsupported(_, url, _):
            presentOperationModel(for: .unarchive)?.setSources([url])
        }
    }
}
