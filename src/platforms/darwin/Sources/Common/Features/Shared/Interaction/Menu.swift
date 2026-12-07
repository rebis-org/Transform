public import Foundation
public import Observation
import Macros

@MainActor
@Observable
@MemberwiseInit
public final class AquaMenuState {
    public var snapshot: AquaMenu = .initial
    public var locale: Locale = .current

    public func apply(_ snapshot: AquaMenu) {
        self.snapshot = snapshot
    }

    public func apply(locale: Locale) {
        self.locale = locale
    }
}

@MemberwiseInit
public struct AquaMenu: Equatable, Hashable, Sendable {
    public var canRunCurrentOperation: Bool
    public var canCancelCurrentOperation: Bool
    public var canBrowseArchive: Bool
    public var showsProgressHUD: Bool
    public var showsToolbar: Bool

    public static let initial = Self(
        canRunCurrentOperation: false,
        canCancelCurrentOperation: false,

        canBrowseArchive: true,
        showsProgressHUD: true,
        showsToolbar: true,
    )
}
