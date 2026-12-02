public import SwiftUI
import AppKit
import Backend
import Browser
import Design
import Home
import Macros
import Onboarding
import Operations
import Queue
import Settings
import Shared

@MemberwiseInit
public struct AquaDetailView: View {
    @Bindable public var model: AquaAppModel

    public var body: some View {
        let progress = model.appSettings.progress
        let showsProgressPanel = progress.showsHUD && !model.taskCenter.activeTasks.isEmpty
        detailColumn
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ProgressHost(model: model, showsPanel: showsProgressPanel)
                    .frame(width: 0, height: 0)
            }
            .background {
                TaskSnapshotForwarder(model: model)
                    .frame(width: 0, height: 0)
            }
            .modifier(WorkbenchSheetPresentation(model: model))
            .onAppear {
                OnboardingParameter.currentStep = max(
                    OnboardingParameter.currentStep,
                    OnboardingStep.dropZone.rawValue,
                )
                OnboardingParameter.hasRecents = !model.home.state.recentArchives.isEmpty
                OnboardingParameter.hasRunningTasks = model.taskCenter.tasks.elements.contains {
                    $0.phase == .running
                }
                let recents = model.home.state.recentArchives
                FireAndForget.run {
                    for url in recents {
                        _ = try? Emission.recover(at: url)
                    }
                }
            }
            .onChange(of: model.home.state.recentArchives) { _, newValue in
                OnboardingParameter.hasRecents = !newValue.isEmpty
            }
            .onChange(of: model.taskCenter.runningTasks) { _, newValue in
                OnboardingParameter.hasRunningTasks = newValue.contains { $0.phase == .running }
            }
            .taskCancelConfirmationAlert(taskCenter: model.taskCenter)
            .environment(\.locale, model.appSettings.appLanguage.locale)
            .id(model.appSettings.appLanguage.locale)
            .alert(
                #localized("mount.failed.title"),
                isPresented: Binding(
                    get: { model.mountFailure != nil },
                    set: { if !$0 { model.dismissMountFailure() } },
                ),
            ) {
                Button(#localized("settings.openSystemSettings")) {
                    model.dismissMountFailure()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button(#localized("menu.ok")) {
                    model.dismissMountFailure()
                }
            } message: {
                Text(#localized("mount.failed.message", model.mountFailure ?? ""))
            }
    }

    private var detailColumn: some View {
        ScrollView {
            let content = VStack(alignment: .leading, spacing: Dimensions.Card.spacing) {
                DropZoneSection { urls in
                    model.openFileSystemURLs(urls)
                }
                .onboardingPopoverTip(step: .dropZone, arrowEdge: .top)

                ArchiveSearchSection(
                    scope: model.appSettings.browserExtension.entrySearchScope,
                    scopeArchives: model.home.state.recentArchives,
                    tuning: model.appSettings.searchTuning,
                    archiveCount: { await EntryIndex.Client.liveValue.archiveCount() },
                    scopedSearch: { await EntryIndex.Client.liveValue.scopedSearch($0, $1, $2) },
                    onOpen: { url in model.home.openDocument(url) },
                )

                RecentArchivesSection(
                    recents: model.home.displayRecents,
                    metadata: model.home.state.recentMetadata,
                    onOpen: { url in model.home.openDocument(url) },
                    onClear: { model.home.clearRecents() },
                    onCreateSample: {
                        if let url = try? SampleArchive.make() {
                            model.home.openDocument(url)
                        }
                    },
                )
                .onboardingPopoverTip(step: .recentArchives, arrowEdge: .top)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(Dimensions.Card.spacing)
            .frame(maxWidth: .infinity, alignment: .topLeading)

            GlassGroup(spacing: Dimensions.Card.spacing) {
                content
            }
        }
        .scrollIndicators(.visible)
        .background {
            Color(NSColor.windowBackgroundColor)
                .ignoresSafeArea()
        }
    }
}

@MemberwiseInit
private struct TaskSnapshotForwarder: View {
    @Bindable private var model: AquaAppModel

    var body: some View {
        EmptyView()
            .onChange(of: model.taskCenter.tasks) { _, _ in
                model.syncSheetsWithAggregate()
            }
    }
}
