public import Foundation

public enum AquaLifecycleDecision: Equatable, Sendable {
    case openings(quickActions: [URL], files: [URL], presentsWorkbench: Bool)

    public var quickActions: [URL] {
        switch self {
        case let .openings(quickActions, _, _):
            quickActions
        }
    }

    public var files: [URL] {
        switch self {
        case let .openings(_, files, _):
            files
        }
    }

    public var presentsWorkbench: Bool {
        switch self {
        case let .openings(_, _, presents):
            presents
        }
    }
}

public enum AquaLifecycleTransition {
    public static func openings(
        _ urls: [URL],
        isQuickAction: (URL) -> Bool,
    ) -> AquaLifecycleDecision {
        var quickActions: [URL] = []
        var files: [URL] = []
        for url in urls {
            if isQuickAction(url) {
                quickActions.append(url)
            } else {
                files.append(url)
            }
        }
        return .openings(
            quickActions: quickActions,
            files: files,
            presentsWorkbench: !urls.isEmpty,
        )
    }
}
