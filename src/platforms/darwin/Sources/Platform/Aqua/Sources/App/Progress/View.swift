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

struct ProgressHost: NSViewRepresentable {
    let model: AquaAppModel
    let showsPanel: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.controller.sync(showsPanel: showsPanel)
        return NSView(frame: .zero)
    }

    func updateNSView(_: NSView, context: Context) {
        context.coordinator.controller.sync(showsPanel: showsPanel)
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.controller.window?.orderOut(nil)
    }

    @MainActor
    final class Coordinator {
        let controller: ProgressWindowController

        init(model: AquaAppModel) {
            controller = ProgressWindowController(model: model)
        }
    }
}
