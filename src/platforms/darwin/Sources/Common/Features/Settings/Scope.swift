package enum SettingsScope: Int, Comparable, Sendable {
    case streamlined = 0
    case standard = 1

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
