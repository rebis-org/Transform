import Backend
import Design
import Macros
import Shared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

enum TaskProgressDetailLayout: Equatable {
    case row
    case stack
}

@MemberwiseEquatable
struct TaskProgressRow: View, Equatable {
    let task: TaskProgressSnapshot
    @EqualityExcluded let onCancel: (TaskProgressSnapshot.ID) -> Void
    @EqualityExcluded let onResume: (TaskProgressSnapshot.ID) -> Void
    @EqualityExcluded var onInspect: ((TaskProgressSnapshot.ID) -> Void)?
    var showsPhaseIcon = false
    var chartSampleCount: Int?
    var percentageFont: Font = .body.monospacedDigit()
    var detailLayout: TaskProgressDetailLayout = .row
    var showsCancelWhenUnavailable = false
    var showsSwipeActions = false
    var confirmationPending = false
    var showsCompletionFeedback = true
    @State private var completionFlash = false

    private var showsCancel: Bool {
        task.isCancellable && task.isActive
    }

    private var isParked: Bool {
        task.phase.isParked
    }

    var body: some View {
        let row = HStack(alignment: .top, spacing: Dimensions.Layout.base) {
            if showsPhaseIcon {
                TaskPhaseIcon(phase: task.phase)
                    .frame(width: Dimensions.Icon.taskPhaseWidth)
                    .completionShine(value: task.phase, isEnabled: task.phase == .completed)
            }

            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                header

                progress

                detailThroughput

                if let chartSampleCount, task.samples.count > 1 {
                    ThroughputChart(samples: task.samples, sampleCount: chartSampleCount)
                        .frame(height: Dimensions.Chart.throughputHeight)
                }
            }
        }
        .padding(.vertical, Dimensions.Row.verticalInset)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.taskRow")
        .accessibilityLabel(task.title)
        .accessibilityValue(accessibilityValue)
        .onTapGesture(count: 2) {
            onInspect?(task.id)
        }

        let cancellableRow = rowWithSwipeActions(row)
            .background {
                RoundedRectangle(cornerRadius: Dimensions.Radius.control, style: .continuous)
                    .fill((completionFlash ? TaskPhase.completed.progressTone : Color.clear).opacity(completionFlash ? 0.18 : 0))
                    .animation(.easeOut(duration: 1.1).respectingReduceMotion, value: completionFlash)
                    .allowsHitTesting(false)
            }
            .contextMenu {
                if let onInspect {
                    Button(#localized("task.showDetails")) {
                        onInspect(task.id)
                    }
                    Divider()
                }
                if isParked {
                    Button(#localized("sheet.resume")) {
                        onResume(task.id)
                    }
                }
                if showsCancel {
                    Button(#localized("common.cancel")) {
                        onCancel(task.id)
                    }
                }
            }
            .onChange(of: task.phase) { _, newPhase in
                guard newPhase.tone.announcesCompletion, showsCompletionFeedback, !AccessibilitySettings.reducesMotion else { return }

                completionFlash = true
                #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                #endif
            }
            .task(id: completionFlash) {
                guard completionFlash else { return }

                try? await Task.sleep(for: .milliseconds(1_200))
                completionFlash = false
            }

        if showsCancel {
            cancellableRow
                .accessibilityAction(named: Text(#localized("task.cancelNamed", task.title))) {
                    onCancel(task.id)
                }
                .accessibilityHint(#localized("task.cancelNamed", task.title))
        } else {
            cancellableRow
        }
    }

    @ContentBuilder
    private func rowWithSwipeActions(_ row: some View) -> some View {
        if showsSwipeActions, showsCancel {
            row.swipeActions(edge: .trailing) {
                Button(#localized("common.cancel"), role: .destructive) {
                    onCancel(task.id)
                }
            }
        } else {
            row
        }
    }

    private var header: some View {
        HStack(spacing: Dimensions.Layout.base) {
            Text(task.title)
                .font(.body)
                .lineLimit(1)
                .help(task.title)

            Spacer(minLength: 8)

            if let percentage = task.percentageText {
                Text(percentage)
                    .font(percentageFont)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
                    .numericTextTransitionIfAllowed()
            }

            cancelButton
        }
    }

    @ContentBuilder private var progress: some View {
        if task.phase == .running || isParked {
            if let fraction = task.fractionCompleted {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(task.phase.progressTone)
            } else if task.phase == .running {
                ProgressView()
                    .tint(task.phase.progressTone)
            }
        }
    }

    @ContentBuilder private var detailThroughput: some View {
        switch detailLayout {
        case .row:
            HStack(spacing: Dimensions.Layout.base) {
                started.layoutPriority(1)
                Spacer(minLength: 0)
                throughput
            }

        case .stack:
            started
            throughput
        }
    }

    @ContentBuilder private var started: some View {
        if let startedAt = task.startedAt {
            Text(Formatting.taskStart(startedAt, now: Date()))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .numericTextTransitionIfAllowed()
                .accessibilityIdentifier("home.taskStarted")
        }
    }

    private var throughput: some View {
        HStack(spacing: Dimensions.Layout.base) {
            if let eta = etaText {
                Text(eta)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .numericTextTransitionIfAllowed()
            }
            if let throughput = task.throughput {
                Text(throughput.formatted())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .numericTextTransitionIfAllowed()
            }
        }
    }

    private var etaText: String? {
        guard task.phase == .running,
              let total = task.totalBytes, total > task.bytesProcessed,
              let throughput = task.throughput, throughput.bytesPerSecond >= 1 else { return nil }

        let remainingSeconds = Double(total - task.bytesProcessed) / throughput.bytesPerSecond
        guard remainingSeconds >= 1 else { return nil }

        let duration = Duration.seconds(remainingSeconds)
        let formatted = duration.formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 1))
        return #localized("queue.eta", formatted)
    }

    @ContentBuilder private var cancelButton: some View {
        if isParked {
            Button(#localized("sheet.resume")) {
                onResume(task.id)
            }
            .controlSize(.small)
            .disabled(confirmationPending)
            .accessibilityLabel(Text(#localized("task.resumeNamed", task.title)))
            .fixedSize()
            .layoutPriority(1)
        }
        if showsCancelWhenUnavailable || showsCancel {
            Button(#localized("common.cancel")) {
                onCancel(task.id)
            }
            .controlSize(.small)
            .disabled(confirmationPending || !showsCancel)
            .accessibilityLabel(Text(#localized("task.cancelNamed", task.title)))
            .fixedSize()
            .layoutPriority(1)
        }
    }

    private var accessibilityValue: String {
        var parts: [String] = []
        if let percentage = task.percentageText {
            parts.append(percentage)
        }
        parts.append(#localized(task.phase.titleKey))
        if let startedAt = task.startedAt {
            parts.append(Formatting.taskStart(startedAt, now: Date()))
        }
        if let throughput = task.throughput {
            parts.append(throughput.formatted())
        }
        return parts.joined(separator: ", ")
    }
}

private struct TaskPhaseIcon: View {
    let phase: TaskPhase

    var body: some View {
        if let symbol = phase.symbol {
            let image = Image(systemName: symbol)
                .accessibilityHidden(true)
                .foregroundStyle(phase.tone.color)
            if phase.tone == .warning || phase.tone == .failure {
                image.symbolEffectWiggleIfAllowed(value: phase)
            } else if phase.tone == .success {
                image.symbolEffectBounceIfAllowed(value: phase)
            } else {
                image
            }
        } else {
            ProgressView()
                .controlSize(.mini)
        }
    }
}

extension TaskPhase {
    var progressTone: Color {
        tone.color
    }
}

extension TaskPhaseTone {
    var color: Color {
        switch self {
        case .active:
            .accentColor

        case .success:
            Palette.success

        case .warning:
            Palette.warning

        case .failure:
            Palette.destructive

        case .neutral:
            .secondary
        }
    }
}
