public import Foundation

public enum AquaLifecycleDecision: Equatable, Sendable {
    case launch(presentsWorkbench: Bool)
    case openings(quickActions: [URL], files: [URL], presentsWorkbench: Bool)
    case reopen
    case activation
    case termination(drainsTasks: Bool)

    public var presentsWorkbench: Bool {
        switch self {
        case let .launch(presents), let .openings(_, _, presents):
            presents

        case .reopen:
            true

        case .activation, .termination:
            false
        }
    }

    public var drainsTasks: Bool {
        if case let .termination(drains) = self { drains } else { false }
    }
}

public enum AquaLifecycleTransition {
    public static func launch(
        showsWorkbenchAtLaunch: Bool,
        testingOverride: Bool,
    ) -> AquaLifecycleDecision {
        .launch(presentsWorkbench: showsWorkbenchAtLaunch || testingOverride)
    }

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

    public static func reopen() -> AquaLifecycleDecision {
        .reopen
    }

    public static func activation() -> AquaLifecycleDecision {
        .activation
    }

    public static func termination(allowsTermination: Bool) -> AquaLifecycleDecision {
        .termination(drainsTasks: !allowsTermination)
    }
}
