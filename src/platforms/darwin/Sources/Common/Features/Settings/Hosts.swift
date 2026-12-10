public import SwiftUI
import Macros

extension EnvironmentValues {
    @Entry public var licensesPane: AnyView?
    @Entry public var changelogPane: AnyView?
    @Entry public var paidPane: AnyView?
    @Entry public var onShowPaidPane: PaidPaneAction?
    @Entry public var hasPaidAccess = false
}

@MemberwiseInit
@MemberwiseEquatable
public struct PaidPaneAction: Equatable {
    @EqualityExcluded private let action: () -> Void

    public func callAsFunction() { action() }
}

private struct HostedPane: View {
    let content: AnyView?

    var body: some View {
        content ?? AnyView(EmptyView())
    }
}

package struct SettingsPaidPane: View {
    @Environment(\.paidPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}

package struct SettingsLicensesPane: View {
    @Environment(\.licensesPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}

package struct SettingsChangelogPane: View {
    @Environment(\.changelogPane)
    private var content

    package var body: some View {
        HostedPane(content: content)
    }
}
