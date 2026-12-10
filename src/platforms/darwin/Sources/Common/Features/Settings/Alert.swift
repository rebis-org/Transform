package import SwiftUI
import Backend
import Macros

extension View {
    package func exportErrorAlert(model: SettingsModel) -> some View {
        alert(
            model.state.exportError ?? #localized("common.operationFailed"),
            isPresented: Binding(
                get: { model.state.exportError != nil },
                set: { if !$0 { model.dismissExportError() } },
            ),
        ) {
            Button(#localized("menu.ok")) { model.dismissExportError() }
        }
    }
}
