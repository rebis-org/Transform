public import SwiftUI
public import TipKit
import Backend
import Foundation
import Macros
import Shared
import Substrate

public func advanceOnboarding(from step: OnboardingStep) {
    let next = max(OnboardingParameter.currentStep, step.rawValue + 1)
    OnboardingParameter.currentStep = min(next, OnboardingStep.completed.rawValue)
}

extension View {
    func advanceOnboardingWhenInvalidated(_ tip: some Tip, from step: OnboardingStep) -> some View {
        task {
            for await status in tip.statusUpdates {
                if case .invalidated = status {
                    advanceOnboarding(from: step)
                }
            }
        }
    }
}

public enum OnboardingTipConfiguration {
    public static func configure() {
        do {
            let datastoreLocation: Tips.ConfigurationOption.DatastoreLocation
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier) != nil {
                datastoreLocation = try .groupContainer(identifier: AppGroup.identifier)
            } else {
                Logs.emit(
                    "onboarding.tipKit.appGroupUnavailable",
                    category: .onboarding,
                    message: "TipKit app group unavailable; using the application datastore",
                )
                datastoreLocation = .applicationDefault
            }
            try Tips.configure([
                .datastoreLocation(datastoreLocation),
                .displayFrequency(.daily),
            ])
        } catch {
            Logs.emit(
                "onboarding.tipKit.configureFailed",
                category: .onboarding,
                level: .error,
                message: failure("configure TipKit"),
                error: error,
            )
        }
    }

    public static func configureForLaunch() {
        #if DEBUG
            if UITestSeed.isActive { return }
        #endif
        configure()
    }

    #if DEBUG
        public static func resetDatastore() {
            do {
                try Tips.resetDatastore()
            } catch {
                Logs.emit(
                    "onboarding.tipKit.resetFailed",
                    category: .onboarding,
                    level: .error,
                    message: failure("reset TipKit"),
                    error: error,
                )
            }
        }
    #endif
}

public enum OnboardingParameter {
    nonisolated(unsafe) public static var currentStepParameter = Tips.Parameter(
        Self.self,
        "currentStep",
        0,
    )

    public static var currentStep: Int {
        get { unsafe currentStepParameter.wrappedValue }
        set {
            guard unsafe currentStepParameter.wrappedValue != newValue else { return }

            unsafe currentStepParameter.wrappedValue = newValue
        }
    }

    nonisolated(unsafe) public static var hasRecentsParameter = Tips.Parameter(
        Self.self,
        "hasRecents",
        false,
    )

    public static var hasRecents: Bool {
        get { unsafe hasRecentsParameter.wrappedValue }
        set {
            guard unsafe hasRecentsParameter.wrappedValue != newValue else { return }

            unsafe hasRecentsParameter.wrappedValue = newValue
        }
    }

    nonisolated(unsafe) public static var hasRunningTasksParameter = Tips.Parameter(
        Self.self,
        "hasRunningTasks",
        false,
    )

    public static var hasRunningTasks: Bool {
        get { unsafe hasRunningTasksParameter.wrappedValue }
        set {
            guard unsafe hasRunningTasksParameter.wrappedValue != newValue else { return }

            unsafe hasRunningTasksParameter.wrappedValue = newValue
        }
    }
}

public enum OnboardingStep: Int, CaseIterable, Sendable {
    case dropZone = 0

    case recentArchives = 1
    case taskCenter = 2

    case completed = 3

    public var id: String {
        "dev.rebis.transform.onboarding.\(rawValue)"
    }

    public var symbolName: String? { content.symbol }

    private static let rows: [Self: Content] = [
        .dropZone: Content(
            titleKey: "onboarding.dropFilesStart",
            messageKey: "onboarding.dropArchivesCompressedFilesFoldersOnto",
            symbol: "arrow.down.doc",
        ),
        .recentArchives: Content(
            titleKey: "onboarding.recentArchives",
            messageKey: "onboarding.openedArchivesAppearQuickAccess",
            symbol: "clock.arrow.circlepath",
            eligibility: .recents,
        ),
        .taskCenter: Content(
            titleKey: "onboarding.trackProgress",
            messageKey: "onboarding.runningTasksAppearTaskCenter",
            symbol: "clock.badge.checkmark",
            eligibility: .tasks,
        ),
        .completed: Content(titleKey: "", messageKey: nil, symbol: nil),
    ]

    private struct Content: Sendable {
        var titleKey: String
        var messageKey: String?
        var symbol: String?
        var eligibility: Eligibility = .always
    }

    private enum Eligibility: Sendable {
        case always
        case recents
        case tasks
    }

    private var content: Content {
        Self.rows[self] ?? Content(titleKey: "", messageKey: nil, symbol: nil)
    }

    public var title: Text {
        Text(verbatim: Localization.string(content.titleKey))
    }

    public var message: Text? {
        content.messageKey.map { Text(verbatim: Localization.string($0)) }
    }

    public var image: Image? {
        symbolName.map { Image(systemName: $0) }
    }

    public var tip: OnboardingTip {
        OnboardingTip(step: self)
    }

    public var eligibilityParameter: Tips.Parameter<Bool>? {
        switch content.eligibility {
        case .always:
            nil

        case .recents:
            unsafe OnboardingParameter.hasRecentsParameter

        case .tasks:
            unsafe OnboardingParameter.hasRunningTasksParameter
        }
    }
}

@MemberwiseInit
public struct OnboardingTip: Tip {
    public let step: OnboardingStep
    public let actionTitle: String?
    public let actionHandler: (@MainActor () -> Void)?

    public var id: String {
        step.id
    }

    public var title: Text {
        step.title
    }

    public var message: Text? {
        step.message
    }

    public var image: Image? {
        step.image
    }

    public var actions: [Action] {
        guard let actionTitle, let actionHandler else { return [] }

        return [
            Action(title: actionTitle) { [step, actionHandler] in
                actionHandler()
                step.tip.complete()
            },
        ]
    }

    public var rules: [Rule] {
        var rules: [Rule] = [
            Tips.Rule(unsafe OnboardingParameter.currentStepParameter) { value in
                PredicateExpressions.Equal(
                    lhs: value,
                    rhs: PredicateExpressions.Value(step.rawValue),
                )
            },
        ]
        if let eligibility = step.eligibilityParameter {
            rules.append(
                Tips.Rule(eligibility) { value in
                    PredicateExpressions.Equal(
                        lhs: value,
                        rhs: PredicateExpressions.Value(true),
                    )
                },
            )
        }
        return rules
    }

    public var options: [any Option] {
        var options: [any Option] = [Tips.MaxDisplayCount(1)]
        if #available(macOS 15.0, iOS 18.0, *) {
            options.append(Tips.MaxDisplayDuration(300))
        }
        return options
    }

    public func complete() {
        invalidate(reason: .actionPerformed)
    }
}
