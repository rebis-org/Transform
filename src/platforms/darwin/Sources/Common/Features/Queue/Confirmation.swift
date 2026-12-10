public import Shared
public import SwiftUI
import Design

public enum TaskCancelConfirmationContent {
    public static var title: String {
        #localized("task.stopOperationTitle")
    }

    public static var cancel: String {
        #localized("common.cancel")
    }

    public static var keepRunning: String {
        #localized("task.keepRunning")
    }

    public static var message: String {
        #localized("task.stopOperationMessage")
    }
}

extension View {
    public func taskCancelConfirmationAlert(taskCenter: TaskCenter) -> some View {
        alert(
            TaskCancelConfirmationContent.title,
            isPresented: Binding(
                get: { taskCenter.cancelConfirmation != nil },
                set: { if !$0 { taskCenter.dismissCancelConfirmation() } },
            ),
        ) {
            Button(TaskCancelConfirmationContent.cancel, role: .destructive) {
                if let id = taskCenter.cancelConfirmation {
                    taskCenter.confirmCancel(id: id)
                }
            }
            Button(TaskCancelConfirmationContent.keepRunning, role: .cancel) {
                taskCenter.dismissCancelConfirmation()
            }
        } message: {
            Text(TaskCancelConfirmationContent.message)
        }
    }
}
