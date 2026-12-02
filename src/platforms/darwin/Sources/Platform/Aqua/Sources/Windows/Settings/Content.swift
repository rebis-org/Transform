import AquaApp
import Backend
import Licenses
import Macros
import Settings
import Shared
import Store
import SwiftUI

struct SettingsContent: View {
    let model: AquaAppModel
    let onSelection: @MainActor @Sendable () -> Void

    var body: some View {
        SettingsView(model: model.settingsModel)
            .environment(\.settingsSelectionDidChange, SettingsSelectionAction(action: onSelection))
            .environment(\.licensesPane, AnyView(AquaLicenses(model: model.licensesModel)))
            .environment(\.paidPane, AnyView(PaidSettingsPane()))
            .environment(\.hasPaidAccess, paidAccess)
            .environment(\.onShowPaidPane, PaidPaneAction {
                model.settingsModel.selectPane(.paid)
            })
            .environment(\.assistant, .liveValue)
            .environment(\.locale, locale)
            .id(locale)
    }

    private var locale: Locale {
        model.appSettings.appLanguage.locale
    }

    private var paidAccess: Bool {
        switch UITestSeed.settingArgument("Tier") {
        case "free":
            false

        case "paid":
            true

        default:
            !PaywallTrait.isEnabled || StoreModel.shared.tier.isPaid
        }
    }
}

@MemberwiseInit(access: "internal")
struct AquaLicenses: View {
    let model: LicensesModel

    var body: some View {
        LicensesView(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
