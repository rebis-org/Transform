import Backend
import Macros
import Queue
import Shared
import SwiftUI

@MemberwiseInit(access: "internal")
struct ProgressPanel: View {
    let model: AquaAppModel
    let onRowsHeight: @MainActor (CGFloat) -> Void

    var body: some View {
        TaskProgressHUD(
            tasks: model.taskCenter.activeTasks,
            showsHeader: false,
            showsSurface: false,
            showsThroughputChart: model.appSettings.progress.showsThroughputChart,
            sampleCount: model.appSettings.progress.sampleCount,
            onCancel: { model.cancelTask($0) },
            onResume: { model.resumeTask($0) },
            onRowsHeightChange: onRowsHeight,
        )
    }
}

struct ProgressHost: View {
    let model: AquaAppModel
    let showsPanel: Bool

    @State private var controller: ProgressWindowController?

    var body: some View {
        Color.clear
            .onAppear {
                let controller = controller ?? ProgressWindowController(model: model)
                self.controller = controller
                controller.sync(showsPanel: showsPanel)
            }
            .onChange(of: showsPanel) { _, shows in
                controller?.sync(showsPanel: shows)
            }
            .onDisappear {
                controller?.window?.orderOut(nil)
            }
    }
}
