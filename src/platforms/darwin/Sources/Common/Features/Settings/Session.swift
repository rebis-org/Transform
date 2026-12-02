public import Backend
public import Observation
public import Shared
public import SwiftUI
import Foundation
import Substrate

public struct SettingsState: Equatable, Sendable {
    public var selectedPane: SettingsPane = .general
    public var searchQuery = ""
    public var exportError: String?

    public var highlightedSectionID: String?
    public var highlightedRowID: String?
    public var highlightedPaneScope: String?
    public var highlightToken = 0

    public init() {}

    mutating func selectPane(_ pane: SettingsPane) {
        selectedPane = pane
    }

    mutating func setSearchQuery(_ query: String) {
        searchQuery = query
    }

    mutating func noteExportFailed(_ message: String) {
        exportError = message
    }

    mutating func dismissExportError() {
        exportError = nil
    }

    mutating func noteHighlight(sectionID: String?, rowID: String?, paneScope: String? = nil) {
        guard let sectionID else {
            highlightedSectionID = nil
            highlightedRowID = nil
            highlightedPaneScope = nil
            return
        }

        highlightedSectionID = sectionID
        highlightedRowID = rowID
        highlightedPaneScope = paneScope ?? SettingsSearchIndex.paneScope(forSectionID: sectionID)
        highlightToken += 1
    }

    mutating func clearHighlight() {
        highlightedSectionID = nil
        highlightedRowID = nil
        highlightedPaneScope = nil
    }
}

@Observable
@MainActor
public final class SettingsModel {
    public private(set) var state = SettingsState()

    public var settings: AppSettingsModel

    private let diagnostics: DiagnosticsClient
    private let panel: PanelClient
    private let workspace: WorkspaceClient
    private let notification: NotificationClient
    private let grantsClient: BookmarkGrantsClient
    private let registry = TaskRegistry<RegistryKey>()

    private enum RegistryKey: Sendable {
        case export
        case supportReport
        case notificationRequest
        case notificationStatus
        case notificationSettings
    }

    public private(set) var notificationAuthorizationStatus: Authorization = .notDetermined

    public var modsDetail: (@MainActor (SettingsModel) -> AnyView)?

    public var modsRulesProvider: (@MainActor () -> [Exclusions.Rule])?

    public var modsRules: [Exclusions.Rule] {
        modsRulesProvider?() ?? []
    }

    public private(set) var bookmarkGrants: [Grant] = []

    public var directoryGrants: [Grant] {
        bookmarkGrants.filter(\.isDirectory)
    }

    public var fileGrantCount: Int {
        bookmarkGrants.count - directoryGrants.count
    }

    public private(set) var capabilities: Capabilities?

    public private(set) var abiHandshake: StdKitABIValidator.Outcome?

    public var supportReport: SupportReport?

    public var onRememberRecentsDisabled: (() -> Void)?

    public init(
        settings: AppSettingsModel,
        diagnostics: DiagnosticsClient = .liveValue,
        panel: PanelClient = .liveValue,
        workspace: WorkspaceClient = .liveValue,
        notification: NotificationClient = .liveValue,
        bookmarkGrants: BookmarkGrantsClient = .liveValue,
    ) {
        self.settings = settings
        self.diagnostics = diagnostics
        self.panel = panel
        self.workspace = workspace
        self.notification = notification
        grantsClient = bookmarkGrants
    }

    public func selectPane(_ pane: SettingsPane) {
        state.selectPane(pane)
    }

    public func setSearchQuery(_ query: String) {
        guard state.searchQuery != query else { return }

        state.setSearchQuery(query)
    }

    public func noteHighlight(sectionID: String?, rowID: String?, paneScope: String? = nil) {
        state.noteHighlight(sectionID: sectionID, rowID: rowID, paneScope: paneScope)
    }

    public func clearHighlight() {
        state.clearHighlight()
    }

    public func dismissExportError() {
        state.dismissExportError()
    }

    public func installDiagnosticsCollectors() {
        diagnostics.installCollectors(settings.diagnostics.value)
    }

    public func updateDiagnostics(_ update: (DiagnosticsPreferences.Projection) -> Void) {
        update(settings.diagnostics)
        installDiagnosticsCollectors()
    }

    public func setCompletionNotifications(_ enabled: Bool) {
        settings.notifications.sendCompletionNotifications = enabled
        guard enabled else { return }

        registry.spawn(.notificationRequest, priority: .utility) { [notification, weak self] in
            await notification.requestAuthorizationIfNeeded()
            let status = await notification.authorizationStatus()
            await self?.setNotificationAuthorization(status)
        }
    }

    public func setAppLanguage(_ language: Language) {
        settings.appLanguage = language
    }

    public func setRememberRecentArchives(_ remember: Bool) {
        let wasRemembering = settings.rememberRecentArchives
        settings.rememberRecentArchives = remember
        if wasRemembering, !remember {
            onRememberRecentsDisabled?()
        }
    }

    public func refreshNotificationAuthorization() {
        registry.spawn(.notificationStatus, priority: .utility) { [notification, weak self] in
            let status = await notification.authorizationStatus()
            await self?.setNotificationAuthorization(status)
        }
    }

    public func requestNotificationAuthorization() {
        registry.spawn(.notificationRequest, priority: .userInitiated) { [notification, weak self] in
            await notification.requestAuthorizationIfNeeded()
            let status = await notification.authorizationStatus()
            await self?.setNotificationAuthorization(status)
        }
    }

    public func openNotificationSystemSettings() {
        registry.spawn(.notificationSettings, priority: .utility) { [notification] in
            await notification.openSystemSettings()
        }
    }

    public func refreshBookmarkGrants() {
        bookmarkGrants = grantsClient.grants()
    }

    public func removeBookmarkGrant(_ grant: Grant) {
        grantsClient.remove(grant)
        refreshBookmarkGrants()
    }

    public func adoptCapabilities(_ matrix: Capabilities) {
        capabilities = matrix
    }

    public func adoptABIHandshake(_ outcome: StdKitABIValidator.Outcome) {
        abiHandshake = outcome
    }

    public func sendSupportReport() {
        let diagnostics = diagnostics
        registry.spawn(.supportReport, priority: .utility) { [weak self] in
            do {
                let report = try await diagnostics.prepareSupportReport()
                await self?.setSupportReport(report)
            } catch {
                await self?.exportFailed(error.localizedDescription)
            }
        }
    }

    public func dismissSupportReport() {
        supportReport = nil
    }

    public func exportDiagnosticBundle(password: String?) {
        let includeLogs = settings.diagnostics.includeLogsInExport
        let trimmed = password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePassword = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        let pathExtension = effectivePassword == nil ? "aar" : "aea"
        export(
            suggestedName:
            "Transform-\(FileTimestamp.make(compactTime: true))-diagnostics.\(pathExtension)",
            pathExtension: pathExtension,
        ) { [diagnostics] destination in
            try await diagnostics.exportBundle(
                destination,
                DiagnosticBundleOptions(
                    includeLogs: includeLogs,
                    password: effectivePassword,
                ),
            )
        }
    }

    public func resetMainWindowFrame() {
        settings.window.frameString = nil
    }

    public func resetSettings() {
        settings.reset()
    }

    private func export(
        suggestedName: String,
        pathExtension: String,
        work: @escaping @Sendable (URL) async throws -> Void,
    ) {
        registry.spawn(.export, priority: .userInitiated) { [panel, workspace, weak self] in
            do {
                guard let destination = try await panel.chooseDestination(suggestedName, pathExtension)
                else { return }

                try await work(destination)
                await workspace.revealInFinder([destination])

                Logs.emit(
                    "settings.export.completed",
                    category: .diagnostics,
                    level: .notice,
                    fields: ["format": .text(pathExtension)],
                )
            } catch {
                Logs.emit(
                    "settings.export.failed",
                    category: .diagnostics,
                    level: .error,
                    message: failure("export settings artifact"),

                    fields: ["format": .text(pathExtension)],
                    error: error,
                )
                await self?.exportFailed(error.localizedDescription)
            }
        }
    }

    private func setNotificationAuthorization(_ status: Authorization) {
        notificationAuthorizationStatus = status
    }

    private func setSupportReport(_ report: SupportReport) {
        supportReport = report
    }

    private func exportFailed(_ message: String) {
        state.noteExportFailed(message)
    }
}
