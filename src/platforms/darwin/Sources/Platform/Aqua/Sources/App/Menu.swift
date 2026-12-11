public import Shared
import Backend

@MainActor
extension AquaMenu {
    public init(model: AquaAppModel, showsToolbar: Bool) {
        self.init(
            canRunCurrentOperation: model.hasRunnableOperation,
            canCancelCurrentOperation: model.hasRunningOperation,
            canBrowseArchive: true,
            showsProgressHUD: model.appSettings.progress.showsHUD,
            showsToolbar: showsToolbar,
        )
    }
}
