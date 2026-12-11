public import SwiftUI
import AppKit
import Backend
import Design
import Onboarding
import Queue
import Settings
import Shared

@MemberwiseInit
public struct AquaSidebarView: View {
    @Bindable public var model: AquaAppModel

    public var body: some View {
        taskCenterSidebar
    }

    private var taskCenterSidebar: some View {
        TaskCenterSection(
            tasks: model.taskCenter.tasks,
            onCancel: { model.cancelTask($0) },
            onResume: { model.resumeTask($0) },
            onClearHistory: { model.taskCenter.clearHistory() },
            headerTrailing: {
                OnboardingSidebarBadge()
            },
            confirmationPending: model.taskCenter.cancelConfirmation != nil,
            showsCompletionFeedback: model.appSettings.tasks.showsCompletionFeedback,
            chartSampleCount: model.appSettings.progress.showsThroughputChart
                ? model.appSettings.progress.sampleCount : nil,
            requestedInspection: model.pendingTaskInspection,
        ) {
            model.pendingTaskInspection = nil
        }
        .onboardingPopoverTip(step: .taskCenter, arrowEdge: .top)
        .frame(
            minWidth: Dimensions.TaskCenterColumn.minWidth,
            idealWidth: Dimensions.TaskCenterColumn.idealWidth,
            maxWidth: Dimensions.TaskCenterColumn.maxWidth,
            maxHeight: .infinity,
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(NSColor.windowBackgroundColor))
    }
}
