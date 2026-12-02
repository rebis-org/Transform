public import Backend
public import Browser
public import Foundation
public import Home
public import Licenses
public import Mods
public import Observation
public import Operations
public import Platform
public import Settings
public import Shared
public import SwiftUI
import AppKit
import Design
import Macros
import Substrate

@Observable
@MainActor
public final class AquaAppModel: OperationSlotHost {
    public let taskCenter: TaskCenter
    public let appSettings: AppSettingsModel
    public let modsRegistry: ModsRegistry?
    private let models: ShellModels
    public var archive: OperationModel?
    public var unarchive: OperationModel?
    public var compress: OperationModel?
    public var decompress: OperationModel?
    public var browserExtension: BrowserModel?
    public var checksum: ChecksumModel?
    public private(set) var mountFailure: String?
    public internal(set) var isProgressPanelDismissed = false
    public internal(set) var pendingExtensionFlows: [ExtensionFlow] = []
    public internal(set) var pendingExternalURLs: [URL] = []
    public var pendingTaskInspection: TaskID?

    package var browser: BrowserModel? {
        get { browserExtension }
        set { browserExtension = newValue }
    }

    private let mount: Mount
    let registry = TaskRegistry<RegistryKey>()

    public enum RegistryKey: Hashable, Sendable {
        case launch
        case mount
        case folderAccess
    }

    public var settingsModel: SettingsModel { models.settingsModel }
    public var home: HomeModel { models.home }
    public var licensesModel: LicensesModel { models.licensesModel }
    package var panel: PanelClient { models.panel }
    package var archiveBackend: ArchiveBackendClient { models.archiveBackend }
    package var mods: ModsClient { modsRegistry?.client ?? .disabled }
    public var modsPane: (@MainActor () -> AnyView)? {
        guard modsRegistry != nil else { return nil }

        return { [weak self] in
            guard let registry = self?.modsRegistry else { return AnyView(EmptyView()) }

            return AnyView(ModsBrowserPane(registry: registry))
        }
    }

    var bookmarkStore: BookmarkStoreClient { models.bookmarkStore }
    private var diagnostics: DiagnosticsClient { models.diagnostics }
    package var folderAccess: FolderAccessClient { models.folderAccess }
    package var volumeCapacity: VolumeCapacityClient { models.volumeCapacity }
    package var uuid: UUIDClient { models.uuid }
    package var sheetScheduler: OperationSheetScheduler { models.sheetScheduler }
    var inFlightAutomation: [OperationModel] = []

    public init(
        taskCenter: TaskCenter,
        appSettings: AppSettingsModel,
        clients: Clients = Clients(),
        mount: Mount = .liveValue,
    ) {
        self.taskCenter = taskCenter
        self.appSettings = appSettings
        self.mount = mount
        if ModsFeature.isSupported {
            let limits: @MainActor () -> [String: Int] = { [weak appSettings] in
                appSettings?.mods.limits ?? [:]
            }
            let choice: @MainActor () -> ModsTransportChoice = { [weak appSettings] in
                ModsTransportChoice(rawValue: appSettings?.mods.transport ?? "") ?? .service
            }
            modsRegistry = ModsRegistry(
                transportFactory: modsTransportFactory(choice: choice),
                limits: limits,
            )
        } else {
            modsRegistry = nil
        }
        models = ShellModels(settings: appSettings, clients: clients)
        settingsModel.modsDetail = { [weak self] _ in
            AnyView(ModsSettingsView(registry: self?.modsRegistry, settings: self?.appSettings))
        }
        settingsModel.modsRulesProvider = { [weak self] in
            self?.modsRegistry?.rules ?? []
        }
        settingsModel.onRememberRecentsDisabled = { [weak self] in
            self?.home.clearRecents()
        }
        home.onDocumentRouted = { [weak self] route in
            self?.routeDocument(route)
        }
        home.onCapabilitiesLoaded = { [weak self] matrix in
            self?.capabilitiesLoaded(matrix)
        }
    }

    public var hasRunnableOperation: Bool {
        Self.operationSlots.contains { $0.get(self)?.canRun == true }
    }

    public var hasRunningOperation: Bool {
        Self.operationSlots.contains { $0.get(self)?.isRunning == true }
    }

    public func onLaunch() {
        DesignMetrics.install(appSettings.tunables.value)
        let temporaryDirectoryPolicy = appSettings.extraction.temporaryDirectoryPolicy
        let cachePreferences = appSettings.cache.value
        let diagnosticsPreferences = appSettings.diagnostics.value
        taskCenter.restorePersisted()
        registry.spawn(.launch) { [weak self] in
            Temporary.setDefaultPolicy(temporaryDirectoryPolicy)
            Cache.run(cachePreferences)
            InstallStaging.sweepOrphans()
            let handshake = StdKitABIValidator.validate()
            await self?.settingsModel.adoptABIHandshake(handshake)
        }
        home.loadCapabilities()
        home.loadRecents()
        diagnostics.installCollectors(diagnosticsPreferences)
    }

    public func openFileSystemURLs(_ urls: [URL]) {
        guard home.state.capabilities != nil else {
            pendingExternalURLs.append(contentsOf: urls)
            return
        }

        let directories = urls.filter(WriteScope.isDirectory)
        var claimedSets: Set<String> = []
        let documents = urls.filter { !WriteScope.isDirectory($0) }.filter { url in
            guard let set = ArchiveLoader.membership(for: url) else { return true }

            let key = set.members[0].standardizedFileURL.fileSystemPath
            if claimedSets.contains(key) { return false }

            claimedSets.insert(key)
            return true
        }

        if !directories.isEmpty {
            presentOperationModel(for: .archive)?.setSources(directories)
        }
        for url in documents {
            home.openDocument(url)
        }
    }

    public func presentChecksum() {
        let subject = browserExtension?.state.archiveURL
        browserExtension = nil
        checksum = ChecksumModel(fileURL: subject)
    }

    public func presentOperation(_ presentation: OperationPresentation) {
        guard let kind = presentation.operationKind else {
            presentBrowserModel()
            return
        }

        presentOperationModel(for: kind)
    }

    public func dismissOperation(_ kind: OperationKind) {
        clearOperationSlot(kind)
        dequeueExtensionFlow()
    }

    public func runCurrentOperation() {
        dispatchToActiveOperation(predicate: \.canRun) { $0.run() }
    }

    public func cancelCurrentOperation() {
        dispatchToActiveOperation(predicate: \.isRunning) { $0.cancel() }
    }

    public func mountArchive(_ archiveURL: URL) {
        bookmarkStore.storeBookmark(archiveURL)
        let mount = mount
        registry.spawn(.mount) { [weak self] in
            do {
                try await mount.mount(archiveURL)
            } catch {
                Logs.emit(
                    "app.mount.failed",
                    category: .app,
                    level: .error,
                    message: failure("mount archive in Finder"),
                    error: error,
                )
                await MainActor.run {
                    self?.mountFailure = error.localizedDescription
                }
            }
        }
    }

    public func dismissMountFailure() {
        mountFailure = nil
    }

    public func progressHUDToggled() {
        appSettings.progress.showsHUD.toggle()
    }

    public func mainWindowFrameChanged(_ frameString: String) {
        appSettings.window.frameString = frameString
    }

    public func cancelTask(_ id: TaskID) {
        taskCenter.requestCancel(id: id)
    }

    public func resumeTask(_ id: TaskID) {
        taskCenter.resume(id: id)
    }

    public func syncSheetsWithAggregate() {
        syncSheetsWithAggregate(onFirstCompletion: nil)
    }

    public func capabilitiesLoaded(_ matrix: Capabilities) {
        applyCapabilities(matrix)
        settingsModel.adoptCapabilities(matrix)
        guard !pendingExternalURLs.isEmpty else { return }

        let pending = pendingExternalURLs
        pendingExternalURLs = []
        openFileSystemURLs(pending)
    }

    private func dispatchToActiveOperation(
        predicate: KeyPath<OperationModel, Bool>,
        intent: (OperationModel) -> Void,
    ) {
        for slot in Self.operationSlots {
            guard let model = slot.get(self), model[keyPath: predicate] else { continue }

            intent(model)
            break
        }
    }

    package static let operationSlots: [OperationSlot<AquaAppModel>] = standardOperationSlots()
}

@MemberwiseInit
public struct Mount: Sendable {
    public var mount: @Sendable (_ url: URL) async throws -> Void
}

extension Mount {
    public static let liveValue = Self { url in
        try await Bookmarks.shared.access(url: url) {
            try await FileProviderDomainRegistry.shared.addDomain(for: url)
        }
    }
}
