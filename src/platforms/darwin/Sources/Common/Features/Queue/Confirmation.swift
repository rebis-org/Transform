public import Shared
public import SwiftUI
import Design

extension View {
    public func taskCancelConfirmationAlert(taskCenter: TaskCenter) -> some View {
        alert(
            #localized("task.stopOperationTitle"),
            isPresented: Binding(
                get: { taskCenter.cancelConfirmation != nil },
                set: { if !$0 { taskCenter.dismissCancelConfirmation() } },
            ),
        ) {
            Button(#localized("common.cancel"), role: .destructive) {
                if let id = taskCenter.cancelConfirmation {
                    taskCenter.confirmCancel(id: id)
                }
            }
            Button(#localized("task.keepRunning"), role: .cancel) {
                taskCenter.dismissCancelConfirmation()
            }
        } message: {
            Text(#localized("task.stopOperationMessage"))
        }
    }
}
