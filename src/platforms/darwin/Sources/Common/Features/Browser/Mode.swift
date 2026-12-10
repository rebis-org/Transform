import Backend

extension BrowserViewMode {
    var titleKey: String {
        switch self {
        case .list:
            "common.list"

        case .icon:
            "common.icon"

        case .outline:
            "browser.outline"

        case .column:
            "browser.column"
        }
    }

    var symbolName: String {
        switch self {
        case .list:
            "list.bullet"

        case .icon:
            "square.grid.2x2"

        case .outline:
            "list.bullet.indent"

        case .column:
            "rectangle.split.3x1"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .icon:
            if #available(macOS 14.4, iOS 17.0, *) { true } else { false }

        case .column,
             .list,
             .outline:
            true
        }
    }

    static var availableCases: [Self] {
        allCases.filter(\.isAvailable)
    }
}

extension BrowserSearchMatchMode {
    var titleKey: String {
        switch self {
        case .automatic:
            "settings.window.tabbing.automatic"

        case .contains:
            "settings.contains"

        case .fuzzy:
            "settings.fuzzy"
        }
    }
}
