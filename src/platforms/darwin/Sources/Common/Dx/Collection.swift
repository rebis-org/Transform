import Macros

@MemberwiseInit
public struct DiagnosticsCollection: Sendable {
    private let marker: PresenceMarker

    public var isEnabled: Bool {
        marker.isRaised
    }

    public func setEnabled(_ isEnabled: Bool) {
        if isEnabled {
            marker.raise()
        } else {
            marker.clear()
        }
    }
}

extension DiagnosticsCollection {
    public static let shared = Self(marker: .collectionSwitch(in: DiagnosticsContainer.root))
}
