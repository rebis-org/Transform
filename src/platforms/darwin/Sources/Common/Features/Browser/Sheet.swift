package import SwiftUI
import Backend
import Design
import Macros
import Shared

#if canImport(AppKit)
    import AppKit
#endif

package struct ArchiveBrowserSheet: View {
    @Bindable package var model: BrowserModel
    let assistantEnabled: Bool
    @State private var sheetHeight: CGFloat = 0
    @State private var passwordEntry: String = ""
    @State private var assistantSearch: Bool = false
    @State private var showsViewOptions: Bool = false

    #if canImport(AppKit)
        @State private var quickLookPanel: BrowserQuickLookPanel
        @State private var previewDragStartWidth: Double?
    #endif

    package init(model: BrowserModel, assistantEnabled: Bool) {
        self.model = model
        self.assistantEnabled = assistantEnabled
        #if canImport(AppKit)
            _quickLookPanel = State(initialValue: BrowserQuickLookPanel(model: model))
        #endif
    }

    package var body: some View {
        #if canImport(AppKit)
            VStack(spacing: 0) {
                headerBar
                Divider()
                noticeBar
                HStack(spacing: 0) {
                    contentArea
                        .padding(.horizontal, Dimensions.Layout.spacious)
                        .onKeyPress(.space) {
                            guard let entry = model.state.selectedEntry, !entry.isDirectory else {
                                return .ignored
                            }

                            quickLookPanel.toggle()
                            return .handled
                        }

                    if let modsPane = model.modsPane?() {
                        modsPane
                    }
                }
                Divider()
                toolbarBar
            }
            .adaptiveSheetWidth(
                minWidth: Dimensions.BrowserSheet.minWidth,
                idealWidth: Dimensions.BrowserSheet.idealWidth,
            )
            .adaptiveSheetHeight($sheetHeight, minHeight: Dimensions.BrowserSheet.minHeight)
            .sheet(isPresented: $showsViewOptions) {
                BrowserViewOptions(model: model) {
                    showsViewOptions = false
                }
                .frame(
                    width: Dimensions.BrowserViewOptions.width,
                    height: Dimensions.BrowserViewOptions.height,
                )
            }
            .interactiveDismissDisabled(model.state.isLoading)
            .onChange(of: model.state.preview) { _, _ in
                quickLookPanel.reload()
            }
            .onDisappear {
                quickLookPanel.close()
            }
            .background {
                PreviewPanelAnchor(controller: quickLookPanel)
            }
            .browserSheetChrome(model: model)
        #else
            NavigationStack {
                VStack(spacing: 0) {
                    noticeBar
                    subtitleBar
                        .padding(.horizontal, Dimensions.Layout.sheet)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    topBreadcrumbBar
                    contentArea
                        .padding(.horizontal, Dimensions.Layout.spacious)
                }
                .navigationTitle(archiveTitle)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { viewOptionsButton }
                    ToolbarItem(placement: .navigationBarLeading) { enclosingFolderButton }
                    ToolbarItem(placement: .navigationBarTrailing) { viewModePicker }
                    ToolbarItem(placement: .navigationBarTrailing) { openSelectedButton }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            model.showInspector()
                        } label: {
                            Label(#localized("common.info"), systemImage: "info.circle")
                        }
                        .disabled(model.state.selectedEntry == nil)
                        .accessibilityIdentifier("browser.entryInfo")
                    }
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                    ToolbarItem(placement: .bottomBar) { searchField }
                }
                .sheet(isPresented: $showsViewOptions) {
                    BrowserViewOptions(model: model) {
                        showsViewOptions = false
                    }
                }
                .navigationDestination(isPresented: inspectorBinding) {
                    if let entry = model.state.selectedEntry {
                        EntryInspector(model: model, entry: entry)
                    }
                }
            }
            .interactiveDismissDisabled(model.state.isLoading)
            .presentationDetents([.large])
            .browserSheetChrome(model: model)
        #endif
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.small) {
            HStack {
                Text(archiveTitle)
                    .font(.headline)

                Spacer(minLength: 0)

                HStack(spacing: Dimensions.Layout.small) {
                    viewModePicker
                    viewOptionsButton
                    closeButton
                }
                .layoutPriority(1)
            }

            topBreadcrumbBar
            subtitleBar
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Dimensions.Layout.sheet)
        .padding(.top, Dimensions.Layout.section)
        .padding(.bottom, Dimensions.Layout.base)
    }

    @ContentBuilder private var topBreadcrumbBar: some View {
        if model.state.showsPathBar {
            breadcrumbBar.frame(minHeight: 18)
        }
    }

    @ContentBuilder private var subtitleBar: some View {
        if let subtitle {
            AdaptiveLineText(
                subtitle,
                font: .caption,
                foregroundStyle: Color.secondary,
                maxWrappedLines: 2,
            )
        }
    }

    private var viewModePicker: some View {
        Picker(#localized("menu.view"), selection: Binding(
            get: { model.state.viewMode },
            set: { model.setViewMode($0) },
        )) {
            ForEach(BrowserViewMode.availableCases, id: \.self) { mode in
                Label(#localized(mode.titleKey), systemImage: mode.symbolName)
                    .tag(mode)
            }
        }
        .browserViewModePickerStyle()
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(#localized("common.viewMode"))
    }

    private var viewOptionsButton: some View {
        Button(#localized("settings.viewOptions")) { showsViewOptions = true }
            .keyboardShortcut("j", modifiers: [.command])
            .accessibilityIdentifier("browser.viewOptions")
    }

    @ContentBuilder private var noticeBar: some View {
        if let notice = model.state.notice {
            NoticeBanner(notice: notice)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Dimensions.Layout.sheet)
                .padding(.vertical, Dimensions.Layout.base)
        }
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { model.state.inspectorPresented },
            set: { newValue in
                if !newValue { model.dismissInspector() }
            },
        )
    }

    private var contentArea: some View {
        Group {
            if model.state.isLoading {
                LoadingView(label: Text(loadingMessage))
            } else if model.state.passwordRequired {
                passwordPrompt
            } else if model.displayEntries.isEmpty {
                emptyContent
            } else {
                browserRow
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
    }

    private var browserRow: some View {
        #if canImport(AppKit)
            HStack(spacing: 0) {
                browserContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.state.showsPreviewPane, !model.state.showsPreviewPanel {
                    previewDivider
                    EntryPreviewPane(model: model)
                }
            }
        #else
            browserContent
                .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }

    #if canImport(AppKit)
        private var previewDivider: some View {
            Divider()
                .overlay {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .frame(width: Dimensions.Layout.base)
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    NSCursor.resizeLeftRight.set()
                                    if previewDragStartWidth == nil {
                                        previewDragStartWidth = model.preferences.previewPaneWidth
                                    }
                                    guard let start = previewDragStartWidth else { return }

                                    model.setPreviewPaneWidth(start - value.translation.width)
                                }
                                .onEnded { _ in
                                    previewDragStartWidth = nil
                                    model.commitPreviewPaneWidth()
                                },
                        )
                }
                .onHover { hovering in
                    if hovering {
                        NSCursor.resizeLeftRight.set()
                    } else if previewDragStartWidth == nil {
                        NSCursor.arrow.set()
                    }
                }
        }
    #endif

    private var archiveTitle: String {
        model.state.archiveURL?.lastPathComponent ?? #localized("browser.sheetTitle")
    }

    private var loadingMessage: String {
        model.state.archiveURL.map {
            #localized("browser.loadingArchiveNamed", $0.lastPathComponent)
        } ?? #localized("browser.loadingArchive")
    }

    @ContentBuilder
    private var emptyContent: some View {
        if model.state.hasQuery {
            ContentUnavailableView.search(text: model.state.searchQuery)
        } else {
            EmptyState(title: #localized("browser.empty"))
        }
    }

    private var passwordPrompt: some View {
        VStack(spacing: Dimensions.Layout.spacious) {
            Image(systemName: "lock.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .padding(Dimensions.Layout.spacious)
                .background {
                    Circle().fill(Color.secondary.opacity(0.1))
                }
                .accessibilityHidden(true)

            Text(#localized("browser.passwordRequired"))
                .font(.callout.weight(.semibold))

            SecureField(#localized("browser.passwordPrompt"), text: $passwordEntry)
                .textContentType(.password)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 280)
                .onSubmitUnlessComposing {
                    guard !passwordEntry.isEmpty else { return }

                    model.submitPassword(passwordEntry)
                }

            Button {
                model.submitPassword(passwordEntry)
            } label: {
                Label(#localized("browser.unlock"), systemImage: "lock.open.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(passwordEntry.isEmpty)
        }
    }

    @ContentBuilder private var browserContent: some View {
        switch model.state.viewMode {
        case .icon:
            if #available(macOS 14.4, iOS 17.0, *) {
                BrowserIcon(model: model)
            } else {
                BrowserList(model: model)
            }

        case .outline:
            BrowserOutline(model: model)

        case .column:
            #if canImport(AppKit)
                BrowserColumnView(model: model)
            #else
                BrowserOutline(model: model)
            #endif

        case .list:
            BrowserList(model: model)
        }
    }

    @ContentBuilder private var enclosingFolderButton: some View {
        if !model.state.pathComponents.isEmpty {
            Button(#localized("browser.enclosingFolder")) {
                model.navigateUp()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .accessibilityIdentifier("browser.enclosingFolder")
        }
    }

    @ContentBuilder private var openSelectedButton: some View {
        if model.state.selectedEntry?.isDirectory == true {
            Button(#localized("common.open")) {
                guard let entry = model.state.selectedEntry else { return }

                model.open(entry)
            }
            .keyboardShortcut(.return, modifiers: [])
            .accessibilityIdentifier("browser.openSelected")
        }
    }

    private var closeButton: some View {
        Button(#localized("common.done")) {
            model.close()
        }
        #if os(macOS)
        .buttonStyle(.borderedProminent)
        #endif
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("browser.done")
    }

    private var toolbarBar: some View {
        HStack(spacing: Dimensions.Layout.spacious) {
            enclosingFolderButton
            openSelectedButton
            Spacer(minLength: 0)
            if model.hasActiveMods {
                Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(#localized("settings.mods")))
                    .help(Text(#localized("settings.mods")))
            }
            searchField
                .keyboardShortcut("f", modifiers: .command)
        }
        .padding(Dimensions.Layout.section)
    }

    private var searchField: some View {
        HStack(spacing: Dimensions.Layout.small) {
            #if os(iOS)
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            #endif
            TextField(
                assistantSearch ? #localized("browser.describeEntriesShow") : #localized("common.search"),
                text: Binding(
                    get: { model.state.searchQuery },
                    set: { model.setSearchQuery($0) },
                ),
            )
            #if os(iOS)
            .textFieldStyle(.plain)
            #else
            .textFieldStyle(.roundedBorder)
            #endif
            .frame(
                minWidth: Dimensions.BrowserSearchField.minWidth,
                idealWidth: Dimensions.BrowserSearchField.idealWidth,
                maxWidth: Dimensions.BrowserSearchField.maxWidth,
            )
            .accessibilityLabel(#localized("browser.searchEntries"))
            .accessibilityIdentifier("browser.searchEntries")
            .onSubmitUnlessComposing {
                guard assistantSearch else { return }

                model.applyNaturalLanguageFilter(model.state.searchQuery)
            }

            if assistantEnabled {
                Button {
                    assistantSearch.toggle()
                    if !assistantSearch {
                        model.clearAssistantFilter()
                    }
                } label: {
                    Image(systemName: "sparkles")
                }
                .buttonStyle(.borderless)
                .accessibilityHint(#localized("browser.filterDeviceAssistant"))
                .accessibilityLabel(#localized("browser.assistantFilter"))
            }
        }
        #if os(iOS)
        .padding(.horizontal, Dimensions.Layout.medium)
        .padding(.vertical, Dimensions.Layout.base)
        .background(Color(uiColor: .systemGray6), in: Capsule())
        #endif
        .overlay(alignment: .bottom) {
            if let filter = model.state.assistantFilter {
                HStack(spacing: Dimensions.Layout.small) {
                    Image(systemName: "sparkles")
                        .accessibilityHidden(true)
                    Text(assistantFilterSummary(filter))
                        .lineLimit(1)
                    Button(#localized("common.reset")) {
                        model.clearAssistantFilter()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .font(.caption)
                .padding(.horizontal, Dimensions.Layout.base)
                .padding(.vertical, Dimensions.Layout.compact)
                .glassSurface(in: Capsule())
                .offset(y: 30)
            }
        }
    }

    private func assistantFilterSummary(_ filter: ArchiveFilterSpec) -> String {
        var parts: [String] = []
        if let name = filter.nameContains {
            parts.append(#localized("browser.filterNameContains", name))
        }
        if let exts = filter.pathExtensions {
            parts.append(".\(exts.joined(separator: ", ."))")
        }
        if let min = filter.minBytes {
            parts.append(#localized("browser.filterMinSize", Formatting.byteCount(UInt64(clamping: min))))
        }
        if let max = filter.maxBytes {
            parts.append(#localized("browser.filterMaxSize", Formatting.byteCount(UInt64(clamping: max))))
        }
        if let days = filter.modifiedWithinDays {
            parts.append(#localized("browser.filterModifiedWithinDays", days))
        }
        return parts.isEmpty
            ? #localized("browser.assistantFilter")
            : parts.joined(separator: ", ")
    }

    private var breadcrumbBar: some View {
        BrowserPathControl(
            pathComponents: model.state.pathComponents,
            archiveName: model.state.archiveURL?.lastPathComponent,
        ) { components in
            model.navigate(to: components)
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let format = model.state.format {
            parts.append(format.rawValue.uppercased())
        }
        if let set = model.membership {
            parts.append(#localized("browser.volumeSet", String(set.members.count)))
        }
        if let totalSize = model.totalUncompressedSize, totalSize > 0 {
            parts.append(#localized("browser.uncompressedSize", Formatting.byteCount(totalSize)))
        }
        if let url = model.state.archiveURL {
            parts.append(url.deletingLastPathComponent().lastPathComponent)
        }
        return parts.isEmpty ? nil : Localization.listJoin(parts)
    }
}

extension View {
    @ContentBuilder
    fileprivate func browserViewModePickerStyle() -> some View {
        if #available(macOS 27.0, iOS 27.0, *) {
            pickerStyle(.tabs)
        } else {
            pickerStyle(.segmented)
        }
    }

    fileprivate func browserSheetChrome(model: BrowserModel) -> some View {
        environment(\.hiddenItemDimmingOpacity, model.preferences.hiddenItemDimmingOpacity)
            .presentedErrorAlert(model: model)
            .modifier(EntryEditingDialogs(model: model))
            .onDisappear {
                model.teardown()
            }
    }
}

private struct EntryEditingDialogs: ViewModifier {
    let model: BrowserModel
    @State private var renameText = ""

    func body(content: Content) -> some View {
        content
            .alert(
                deletionTitle,
                isPresented: deletionBinding,
                presenting: model.state.pendingDeletion,
            ) { entry in
                Button(#localized("common.delete"), role: .destructive) {
                    model.deleteEntry(entry)
                }
                Button(#localized("common.cancel"), role: .cancel) {
                    model.cancelDeletion()
                }
            }
            .alert(
                #localized("browser.renameEntry"),
                isPresented: renameBinding,
                presenting: model.state.renameTarget,
            ) { target in
                TextField(#localized("browser.renameEntry"), text: $renameText)
                Button(#localized("common.rename")) {
                    model.renameEntry(target, to: trimmedRename)
                }
                .disabled(trimmedRename.isEmpty || trimmedRename == target.path)
                Button(#localized("common.cancel"), role: .cancel) {
                    model.cancelRename()
                }
            }
            .onChange(of: model.state.renameTarget) { _, target in
                renameText = target?.path ?? ""
            }
    }

    private var deletionTitle: String {
        #localized("browser.deleteEntryMessage", model.state.pendingDeletion?.name ?? "")
    }

    private var deletionBinding: Binding<Bool> {
        Binding(
            get: { model.state.pendingDeletion != nil },
            set: { if !$0 { model.cancelDeletion() } },
        )
    }

    private var renameBinding: Binding<Bool> {
        Binding(
            get: { model.state.renameTarget != nil },
            set: { if !$0 { model.cancelRename() } },
        )
    }

    private var trimmedRename: String {
        renameText.trimmingCharacters(in: .whitespaces)
    }
}
