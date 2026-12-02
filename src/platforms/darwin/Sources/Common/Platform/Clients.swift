public import Home
public import Licenses
public import Operations
public import Shared
package import Settings
import Store

public struct Clients: Sendable {
    public var archiveBackend = ArchiveBackendClient.liveValue
    public var bookmarkStore = BookmarkStoreClient.liveValue
    public var clock = ClockClient.liveValue
    public var diagnostics = DiagnosticsClient.liveValue
    public var folderAccess = FolderAccessClient.liveValue
    public var licenses = LicensesClient.liveValue
    public var notification = NotificationClient.liveValue
    public var panel = PanelClient.liveValue
    public var recentArchives = RecentArchivesClient.liveValue
    public var uuid = UUIDClient.liveValue
    public var volumeCapacity = VolumeCapacityClient.liveValue
    public var workspace = WorkspaceClient.liveValue

    public init() {}
}

extension Clients {
    public func gatedForPaidFormats() -> Clients {
        var gated = self
        gated.archiveBackend = archiveBackend.gatingPaidFormats {
            StoreModel.currentTierIsPaid()
        }
        return gated
    }
}

@MainActor
package struct ShellModels {
    package let settingsModel: SettingsModel
    package let licensesModel: LicensesModel
    package let home: HomeModel
    package let sheetScheduler: OperationSheetScheduler
    package let panel: PanelClient
    package let archiveBackend: ArchiveBackendClient
    package let bookmarkStore: BookmarkStoreClient
    package let diagnostics: DiagnosticsClient
    package let folderAccess: FolderAccessClient
    package let volumeCapacity: VolumeCapacityClient
    package let uuid: UUIDClient

    package init(settings: AppSettingsModel, clients: Clients, panel: PanelClient? = nil) {
        _ = StoreModel.shared
        let gatedClients = clients.gatedForPaidFormats()
        settingsModel = SettingsModel(
            settings: settings,
            diagnostics: gatedClients.diagnostics,
            panel: gatedClients.panel,
            workspace: gatedClients.workspace,
            notification: gatedClients.notification,
        )
        licensesModel = LicensesModel(licensesClient: gatedClients.licenses)
        home = HomeModel(
            settings: settings,
            archiveBackend: gatedClients.archiveBackend,
            recentArchivesClient: gatedClients.recentArchives,
        )
        sheetScheduler = OperationSheetScheduler(clock: gatedClients.clock)
        self.panel = panel ?? gatedClients.panel
        archiveBackend = gatedClients.archiveBackend
        bookmarkStore = gatedClients.bookmarkStore
        diagnostics = gatedClients.diagnostics
        folderAccess = gatedClients.folderAccess
        volumeCapacity = gatedClients.volumeCapacity
        uuid = gatedClients.uuid
    }
}
