public import Backend
public import Design
public import Foundation
import Macros
import Shared

@MemberwiseInit
public struct PreviewSurfaces: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public static let pane = Self(rawValue: 1 << 0)
    public static let panel = Self(rawValue: 1 << 1)
}

@MemberwiseInit
public struct BrowserArchive: Equatable, Sendable {
    public var url: URL
    public var format: Format
}

@MemberwiseInit
public struct BrowserState: Equatable, Sendable {
    public var windowPreferences: BrowserPreferences = .init()
    public var showsPathBar: Bool = true
    public var archive: BrowserArchive?
    public var allEntries: [StdKitListedEntry] = []
    public var pathComponents: [String] = []
    public var selectedEntry: Entry?
    public var selectedEntryIDs: Set<ArchiveEntryID> = []
    public var inspectorPresented: Bool = false
    public var previewSurfaces: PreviewSurfaces = []
    public var preview: EntryPreviewState = .hidden
    public var searchQuery: String = ""
    public var assistantFilter: ArchiveFilterSpec?
    public var notice: String?
    public var isLoading: Bool = false
    public var treeNodes: [Node] = []
    public var isBuildingTree: Bool = false
    public var errors: ErrorQueue = .init()
    public var password: String?
    public var passwordRequired: Bool = false
    public var isRewriting: Bool = false
    public var pendingDeletion: Entry?
    public var renameTarget: Entry?

    public var viewMode: BrowserViewMode {
        get { windowPreferences.defaultViewMode }
        set { windowPreferences.defaultViewMode = newValue }
    }

    public var sortKey: Sort.Key {
        get { windowPreferences.defaultSortKey }
        set { windowPreferences.defaultSortKey = newValue }
    }

    public var sortAscending: Bool {
        get { windowPreferences.defaultSortAscending }
        set { windowPreferences.defaultSortAscending = newValue }
    }

    public var showsHiddenFiles: Bool {
        get { windowPreferences.showsHiddenFiles }
        set { windowPreferences.showsHiddenFiles = newValue }
    }

    public var archiveURL: URL? {
        archive?.url
    }

    public var format: Format? {
        archive?.format
    }

    public var showsPreviewPane: Bool {
        previewSurfaces.contains(.pane)
    }

    public var showsPreviewPanel: Bool {
        previewSurfaces.contains(.panel)
    }

    public var isPreviewVisible: Bool {
        !previewSurfaces.isEmpty
    }

    public var hasQuery: Bool {
        !searchQuery.isEmpty || assistantFilter != nil
    }
}

public enum BrowserTransition {
    public static func show(_ state: inout BrowserState, url: URL, format: Format, password: String?) {
        state.archive = BrowserArchive(url: url, format: format)
        state.pathComponents = []
        state.allEntries = []
        state.password = password
        state.treeNodes = []
        state.isBuildingTree = false
        state.selectedEntry = nil
        state.selectedEntryIDs = []
        state.inspectorPresented = false
        state.preview = .hidden
        state.searchQuery = ""
        state.assistantFilter = nil
        state.notice = nil
        state.errors.clear()
        state.passwordRequired = false
        state.isRewriting = false
        state.pendingDeletion = nil
        state.renameTarget = nil
        state.isLoading = true
    }

    public static func navigate(to components: [String], _ state: inout BrowserState) {
        state.pathComponents = components
        clearSelection(&state)
    }

    public static func navigateUp(_ state: inout BrowserState) {
        guard !state.pathComponents.isEmpty else { return }

        state.pathComponents.removeLast()
        clearSelection(&state)
    }

    public static func open(_ entry: borrowing Entry, _ state: inout BrowserState) {
        guard entry.isDirectory else { return }

        state.pathComponents.append(entry.name)
        clearSelection(&state)
    }

    public static func select(_ entry: Entry?, _ state: inout BrowserState) {
        state.selectedEntry = entry
        state.selectedEntryIDs = []
        state.inspectorPresented = false
        state.preview = .hidden
    }

    public static func select(entries: consuming [Entry], allowsMultipleSelection: Bool, _ state: inout BrowserState) {
        state.selectedEntryIDs = allowsMultipleSelection ? Set(entries.map(\.id)) : []
        state.selectedEntry = entries.last
        state.inspectorPresented = false
        state.preview = .hidden
    }

    public static func selectAll(displayedEntries: consuming [Entry], allowsMultipleSelection: Bool, _ state: inout BrowserState) {
        if allowsMultipleSelection {
            state.selectedEntryIDs = Set(displayedEntries.map(\.id))
            state.selectedEntry = displayedEntries.last
        } else {
            state.selectedEntryIDs = []
            state.selectedEntry = displayedEntries.first
        }
        state.inspectorPresented = false
        state.preview = .hidden
    }

    public static func setSearchQuery(_ query: String, _ state: inout BrowserState) {
        state.searchQuery = query
        state.assistantFilter = nil
        clearSelection(&state)
    }

    public static func setAssistantFilter(_ filter: ArchiveFilterSpec?, _ state: inout BrowserState) {
        state.assistantFilter = filter?.isEmpty == true ? nil : filter
        clearSelection(&state)
    }

    public static func clearSelection(_ state: inout BrowserState) {
        state.selectedEntry = nil
        state.selectedEntryIDs = []
        state.inspectorPresented = false
        state.preview = .hidden
    }

    public static func setPreview(_ preview: EntryPreviewState, _ state: inout BrowserState) {
        state.preview = preview
    }

    public static func receiveEntries(_ entries: consuming [StdKitListedEntry], _ state: inout BrowserState) {
        state.allEntries = entries
        state.treeNodes = []
        state.isBuildingTree = !entries.isEmpty
        state.notice = entries.isEmpty ? #localized("browser.archiveEmpty") : nil
        state.isLoading = false
    }

    public static func receiveListingFailed(_ error: any Error, _ state: inout BrowserState) {
        state.allEntries = []
        state.treeNodes = []
        state.isBuildingTree = false
        state.notice = nil
        if let stdk = error as? StdKitError, stdk.code == .passwordRequired {
            state.passwordRequired = true
            state.errors.clear()
        } else {
            state.errors.present(OperationError(
                title: #localized("browser.couldNotRead"),
                message: error.localizedDescription,
            ))
        }
        state.isLoading = false
    }

    public static func receiveTree(_ nodes: [Node], _ state: inout BrowserState) {
        state.treeNodes = nodes
        state.isBuildingTree = false
    }

    public static func noteInstallFailed(_ state: inout BrowserState, message: String) {
        state.errors.present(OperationError(
            title: #localized("browser.installApplicationFailed"),
            message: message,
        ))
    }

    public static func dismissError(_ state: inout BrowserState) {
        state.errors.dismiss()
    }

    public static func beginRewrite(_ state: inout BrowserState) {
        state.pendingDeletion = nil
        state.renameTarget = nil
        state.selectedEntry = nil
        state.selectedEntryIDs = []
        state.inspectorPresented = false
        state.preview = .hidden
        state.isRewriting = true
        state.isLoading = true
    }

    public static func endRewrite(_ state: inout BrowserState) {
        state.isRewriting = false
        state.isLoading = false
    }

    public static func requestDeletion(_ entry: Entry, _ state: inout BrowserState) {
        state.pendingDeletion = entry
    }

    public static func cancelDeletion(_ state: inout BrowserState) {
        state.pendingDeletion = nil
    }

    public static func requestRename(_ entry: Entry, _ state: inout BrowserState) {
        state.renameTarget = entry
    }

    public static func cancelRename(_ state: inout BrowserState) {
        state.renameTarget = nil
    }

    public static func noteEditFailed(_ error: any Error, _ state: inout BrowserState) {
        state.errors.present(OperationError(
            title: #localized("browser.couldNotEdit"),
            message: error.localizedDescription,
        ))
    }
}
