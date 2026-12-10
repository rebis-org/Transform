public import SwiftUI
import Backend
import Design
import Shared
import TipKit

public struct OnboardingSidebarBadge: View {
    public init() {}

    @State private var currentStep = OnboardingParameter.currentStep
    @State private var isPopoverPresented = false

    public var body: some View {
        badgeBody
    }

    @ContentBuilder private var badgeBody: some View {
        let step = OnboardingStep(rawValue: currentStep) ?? .completed
        if step != .completed {
            Button {
                isPopoverPresented.toggle()
            } label: {
                Image(systemName: "lightbulb")
                    .symbolRenderingMode(.hierarchical)
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                            .offset(x: 5, y: -5)
                    }
                    .accessibilityLabel(#localized("onboarding.onboardingTips"))
            }
            .buttonStyle(.borderless)
            .help(#localized("onboarding.showOnboardingTips"))
            .popover(
                isPresented: $isPopoverPresented,
                attachmentAnchor: .rect(.bounds),
                arrowEdge: .top,
            ) {
                OnboardingBadgePopover(
                    step: step,
                    currentStep: $currentStep,
                    isPresented: $isPopoverPresented,
                )
            }
            .task {
                for await step in Self.stepUpdates() {
                    currentStep = step
                }
            }
        }
    }

    static func stepUpdates() -> AsyncStream<Int> {
        AsyncStream { continuation in
            let task = OwnedTask.run {
                await withTaskGroup(of: Void.self) { group in
                    for step in OnboardingStep.allCases where step != .completed {
                        group.addTask {
                            let tip = step.tip
                            for await status in tip.statusUpdates {
                                guard case .invalidated = status else { continue }

                                advanceOnboarding(from: step)
                                continuation.yield(OnboardingParameter.currentStep)
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct OnboardingBadgePopover: View {
    let step: OnboardingStep
    @Binding var currentStep: Int
    @Binding var isPresented: Bool

    var body: some View {
        let tip = step.tip
        VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
            OnboardingTipContent(
                image: tip.image,
                title: tip.title,
                message: tip.message,
            )

            HStack(spacing: 0) {
                Spacer(minLength: 0)

                Button(#localized("onboarding.next")) {
                    tip.complete()
                    if step == OnboardingStep.allCases.last(where: { $0 != .completed }) {
                        isPresented = false
                    }
                }
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }
}

struct OnboardingTipContent: View {
    let image: Image?
    let title: Text?
    let message: Text?

    var body: some View {
        HStack(alignment: .top, spacing: Dimensions.Layout.spacious) {
            if let image {
                image
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .symbolEffectAppearIfAllowed(isActive: true)
            }
            VStack(alignment: .leading, spacing: Dimensions.Layout.compact) {
                if let title {
                    title
                        .font(.headline)
                }
                if let message {
                    message
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

public struct OnboardingPopoverTipModifier: ViewModifier {
    public let step: OnboardingStep
    public let arrowEdge: Edge
    private let tip: OnboardingTip

    public init(
        step: OnboardingStep,
        arrowEdge: Edge = .top,
        actionTitle: String? = nil,
        onAction: (@MainActor () -> Void)? = nil,
    ) {
        self.step = step
        self.arrowEdge = arrowEdge
        tip = OnboardingTip(step: step, actionTitle: actionTitle, actionHandler: onAction)
    }

    public func body(content: Content) -> some View {
        content
            .popoverTip(tip, arrowEdge: arrowEdge)
            .advanceOnboardingWhenInvalidated(tip, from: step)
    }
}

extension View {
    public func onboardingPopoverTip(
        step: OnboardingStep,
        arrowEdge: Edge = .top,
        actionTitle: String? = nil,
        onAction: (@MainActor () -> Void)? = nil,
    ) -> some View {
        modifier(OnboardingPopoverTipModifier(
            step: step,
            arrowEdge: arrowEdge,
            actionTitle: actionTitle,
            onAction: onAction,
        ))
    }
}
