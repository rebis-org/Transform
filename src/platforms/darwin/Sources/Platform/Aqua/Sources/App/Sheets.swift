public import SwiftUI
import Backend
import Browser
import Operations
import Settings
import Shared

@MemberwiseInit
struct WorkbenchSheetPresentation: ViewModifier {
    @Bindable private var model: AquaAppModel

    func body(content: Content) -> some View {
        content
            .operationSheet(model: sheetBinding(for: \.archive, kind: .archive)) { model in
                OperationSheetView(model: model)
            }
            .operationSheet(model: sheetBinding(for: \.unarchive, kind: .unarchive)) { model in
                OperationSheetView(model: model)
            }
            .operationSheet(model: sheetBinding(for: \.compress, kind: .compress)) { model in
                OperationSheetView(model: model)
            }
            .operationSheet(model: sheetBinding(for: \.decompress, kind: .decompress)) { model in
                OperationSheetView(model: model)
            }
            .sheet(item: browserBinding) { model in
                ArchiveBrowserSheet(
                    model: model,
                    assistantEnabled: self.model.settingsModel.settings.assistant.enabled,
                )
            }
            .sheet(item: checksumBinding) { model in
                ChecksumSheet(model: model) {
                    self.model.checksum = nil
                }
            }
    }

    private var checksumBinding: Binding<ChecksumModel?> {
        Binding(
            get: { model.checksum },
            set: { newValue in
                if newValue == nil {
                    model.checksum = nil
                }
            },
        )
    }

    private func sheetBinding(
        for keyPath: KeyPath<AquaAppModel, OperationModel?>,
        kind: OperationKind,
    ) -> Binding<OperationModel?> {
        Binding(
            get: { model[keyPath: keyPath] },
            set: { newValue in
                if newValue == nil {
                    model.dismissOperation(kind)
                }
            },
        )
    }

    private var browserBinding: Binding<BrowserModel?> {
        Binding(
            get: { model.browserExtension },
            set: { newValue in
                if newValue == nil {
                    model.browserExtension = nil
                }
            },
        )
    }
}
