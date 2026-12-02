import Backend
import Design
import Macros
import Shared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

struct TaskPresentation {
    let task: TaskProgressSnapshot

    enum ProgressKind {
        case hidden
        case determinate
        case indeterminate
    }

    var title: String { task.title }

    var phaseTitle: String { #localized(task.phase.titleKey) }

    var percentage: String? { task.percentageText }

    var fraction: Double? { task.fractionCompleted }

    var tone: Color { task.phase.tone.color }

    var isParked: Bool { task.phase.isParked }

    var progressKind: ProgressKind {
        guard task.phase == .running || isParked else { return .hidden }

        if task.fractionCompleted != nil { return .determinate }

        return task.phase == .running ? .indeterminate : .hidden
    }

    var startedText: String? { task.startedAt.map { Formatting.taskStart($0, now: Date()) } }

    var throughputText: String? { task.throughput?.formatted() }

    var etaText: String? {
        guard task.phase == .running,
              let total = task.totalBytes, total > task.bytesProcessed,
              let throughput = task.throughput, throughput.bytesPerSecond >= 1
        else {
            return nil
        }

        let remainingSeconds = Double(total - task.bytesProcessed) / throughput.bytesPerSecond
        guard remainingSeconds >= 1 else { return nil }

        let duration = Duration.seconds(remainingSeconds)
        let formatted = duration.formatted(
            .units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 1),
        )
        return #localized("queue.eta", formatted)
    }

    var sizeText: String {
        guard let total = task.totalBytes, total > 0 else {
            return Formatting.byteCount(task.bytesProcessed)
        }

        return #localized(
            "task.bytesOfTotal",
            Formatting.byteCount(task.bytesProcessed),
            Formatting.byteCount(total),
        )
    }

    var detailFields: [TaskDetailField] {
        var fields: [TaskDetailField] = []

        if let operation = task.operation {
            fields += [
                .init(labelKey: "common.kind", value: #localized("operation.\(operation.kind.rawValue)")),
                .init(labelKey: "task.field.source", value: operation.sources.map(\.path).joined(separator: "\n")),
                .init(labelKey: "common.destination", value: operation.destination.fileSystemPath),
            ]
        }
        fields.append(.init(labelKey: "common.size", value: sizeText))
        if let startedAt = task.startedAt {
            fields.append(.init(labelKey: "common.date", value: Formatting.fullTimestamp(startedAt)))
        }
        if let throughputText {
            fields.append(.init(labelKey: "task.field.throughput", value: throughputText))
        }
        if let bytes = task.dictionaryContentBytes {
            fields.append(.init(labelKey: "task.field.dictionary", value: Formatting.byteCount(bytes)))
        }
        if task.phase.carriesMessage, let message = task.detail, !message.isEmpty {
            fields.append(.init(labelKey: "task.field.message", value: message))
        }

        return fields
    }

    var showsCancel: Bool { task.isCancellable && task.isActive }

    var actions: [TaskAction] {
        var actions: [TaskAction] = [.inspect]
        if isParked {
            actions.append(.resume)
        }
        if showsCancel {
            actions.append(.cancel)
        }
        return actions
    }

    var accessibilityValue: String {
        var parts: [String] = []
        if let percentage {
            parts.append(percentage)
        }
        parts.append(phaseTitle)
        if let startedText {
            parts.append(startedText)
        }
        if let throughputText {
            parts.append(throughputText)
        }
        return parts.joined(separator: ", ")
    }
}

enum TaskAction: Hashable {
    case inspect
    case resume
    case cancel

    var titleKey: String {
        switch self {
        case .inspect:
            "task.showDetails"

        case .resume:
            "sheet.resume"

        case .cancel:
            "common.cancel"
        }
    }

    func accessibilityLabel(taskTitle: String) -> String {
        switch self {
        case .inspect:
            #localized("task.showDetails")

        case .resume:
            #localized("task.resumeNamed", taskTitle)

        case .cancel:
            #localized("task.cancelNamed", taskTitle)
        }
    }
}

struct TaskDetailField: Identifiable {
    let labelKey: String
    let value: String

    var id: String { labelKey }
}

enum TaskRowStyle: Equatable {
    case panel
    case card
    case gallery

    var showsPhaseIcon: Bool { self != .panel }

    var percentageFont: Font {
        switch self {
        case .card:
            .caption.monospacedDigit()

        case .gallery, .panel:
            .body.monospacedDigit()
        }
    }

    var detailLayout: TaskRowDetailLayout { if self == .card { .stack } else { .row } }

    var showsSwipeActions: Bool { self == .card }

    var showsCancelWhenUnavailable: Bool { self == .panel }
}

enum TaskRowDetailLayout: Equatable {
    case row
    case stack
}

@MemberwiseEquatable
struct TaskProgressRow: View, Equatable {
    let task: TaskProgressSnapshot
    @EqualityExcluded let onCancel: (TaskProgressSnapshot.ID) -> Void
    @EqualityExcluded let onResume: (TaskProgressSnapshot.ID) -> Void
    @EqualityExcluded var onInspect: ((TaskProgressSnapshot.ID) -> Void)?
    var style: TaskRowStyle = .panel
    var chartSampleCount: Int?
    var confirmationPending = false
    var showsCompletionFeedback = true
    @State private var completionFlash = false

    private var presentation: TaskPresentation { TaskPresentation(task: task) }

    var body: some View {
        let presentation = presentation
        let row = HStack(alignment: .top, spacing: Dimensions.Layout.base) {
            if style.showsPhaseIcon {
                TaskPhaseIcon(phase: task.phase)
                    .frame(width: Dimensions.Icon.taskPhaseWidth)
                    .completionShine(value: task.phase, isEnabled: task.phase == .completed)
            }

            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                header(presentation)

                progress(presentation)

                detailThroughput(presentation)

                if let chart = task.throughputChart(sampleCount: chartSampleCount) {
                    chart
                        .frame(height: Dimensions.Chart.throughputHeight)
                }
            }
        }
        .padding(.vertical, Dimensions.Row.verticalInset)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.taskRow")
        .accessibilityLabel(task.title)
        .accessibilityValue(presentation.accessibilityValue)
        .onTapGesture(count: 2) {
            onInspect?(task.id)
        }

        let cancellableRow = rowWithSwipeActions(row, presentation: presentation)
            .debugRender()
            .background {
                RoundedRectangle(cornerRadius: Dimensions.Radius.control, style: .continuous)
                    .fill(
                        (completionFlash ? TaskPhase.completed.tone.color : Color.clear)
                            .opacity(completionFlash ? 0.18 : 0),
                    )
                    .animation(.easeOut(duration: 1.1).respectingReduceMotion, value: completionFlash)
                    .allowsHitTesting(false)
            }
            .contextMenu {
                actionsMenu(presentation)
            }
            .onChange(of: task.phase) { _, newPhase in
                guard newPhase.tone.announcesCompletion, showsCompletionFeedback,
                      !AccessibilitySettings.reducesMotion
                else {
                    return
                }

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

        if presentation.showsCancel {
            let label = TaskAction.cancel.accessibilityLabel(taskTitle: task.title)
            cancellableRow
                .accessibilityAction(named: Text(label)) {
                    onCancel(task.id)
                }
                .accessibilityHint(label)
        } else {
            cancellableRow
        }
    }

    private func header(_ presentation: TaskPresentation) -> some View {
        HStack(spacing: Dimensions.Layout.base) {
            Text(task.title)
                .font(.body)
                .lineLimit(1)
                .help(task.title)

            Spacer(minLength: 8)

            if let percentage = presentation.percentage {
                Text(percentage)
                    .font(style.percentageFont)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
                    .numericTextTransitionIfAllowed()
            }

            actionButtons(presentation)
        }
    }

    @ContentBuilder
    private func actionButtons(_ presentation: TaskPresentation) -> some View {
        if presentation.isParked {
            actionButton(.resume)
                .disabled(confirmationPending)
        }
        if style.showsCancelWhenUnavailable || presentation.showsCancel {
            actionButton(.cancel)
                .disabled(confirmationPending || !presentation.showsCancel)
        }
    }

    private func actionButton(_ action: TaskAction) -> some View {
        Button(#localized(action.titleKey)) {
            switch action {
            case .inspect:
                onInspect?(task.id)

            case .resume:
                onResume(task.id)

            case .cancel:
                onCancel(task.id)
            }
        }
        .controlSize(.small)
        .accessibilityLabel(Text(action.accessibilityLabel(taskTitle: task.title)))
        .fixedSize()
        .layoutPriority(1)
    }

    @ContentBuilder
    private func progress(_ presentation: TaskPresentation) -> some View {
        switch presentation.progressKind {
        case .hidden:
            EmptyView()

        case .determinate:
            if let fraction = presentation.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(presentation.tone)
            }

        case .indeterminate:
            ProgressView()
                .tint(presentation.tone)
        }
    }

    @ContentBuilder
    private func detailThroughput(_ presentation: TaskPresentation) -> some View {
        switch style.detailLayout {
        case .row:
            HStack(spacing: Dimensions.Layout.base) {
                started(presentation).layoutPriority(1)
                Spacer(minLength: 0)
                throughput(presentation)
            }

        case .stack:
            started(presentation)
            throughput(presentation)
        }
    }

    @ContentBuilder
    private func started(_ presentation: TaskPresentation) -> some View {
        if let startedText = presentation.startedText {
            Text(startedText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .numericTextTransitionIfAllowed()
                .accessibilityIdentifier("home.taskStarted")
        }
    }

    private func throughput(_ presentation: TaskPresentation) -> some View {
        HStack(spacing: Dimensions.Layout.base) {
            if let eta = presentation.etaText {
                Text(eta)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .numericTextTransitionIfAllowed()
            }
            if let throughput = presentation.throughputText {
                Text(throughput)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .numericTextTransitionIfAllowed()
            }
        }
    }

    @ContentBuilder
    private func actionsMenu(_ presentation: TaskPresentation) -> some View {
        let actions = presentation.actions
        if actions.contains(.inspect), let onInspect {
            Button(#localized(TaskAction.inspect.titleKey)) {
                onInspect(task.id)
            }
            Divider()
        }
        if actions.contains(.resume) {
            Button(#localized(TaskAction.resume.titleKey)) {
                onResume(task.id)
            }
        }
        if actions.contains(.cancel) {
            Button(#localized(TaskAction.cancel.titleKey)) {
                onCancel(task.id)
            }
        }
    }

    @ContentBuilder
    private func rowWithSwipeActions(
        _ row: some View,
        presentation: TaskPresentation,
    ) -> some View {
        if style.showsSwipeActions, presentation.showsCancel {
            row.swipeActions(edge: .trailing) {
                Button(#localized(TaskAction.cancel.titleKey), role: .destructive) {
                    onCancel(task.id)
                }
            }
        } else {
            row
        }
    }
}

private struct TaskPhaseIcon: View {
    let phase: TaskPhase

    var body: some View {
        if let symbol = phase.symbol {
            let image = Image(systemName: symbol)
                .accessibilityHidden(true)
                .foregroundStyle(phase.tone.color)
            switch phase.tone {
            case .failure, .warning:
                image.symbolEffectWiggleIfAllowed(value: phase)

            case .success:
                image.symbolEffectBounceIfAllowed(value: phase)

            case .active, .neutral:
                image
            }
        } else {
            ProgressView()
                .controlSize(.mini)
        }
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

#if DEBUG

    struct TaskStateGallery: View {
        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Dimensions.Layout.section) {
                    ForEach(TaskPhase.allCases, id: \.self) { phase in
                        WorkbenchCard {
                            VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                                HStack {
                                    Text(verbatim: phase.rawValue)
                                        .font(.headline)

                                    Spacer()

                                    Text(verbatim: phase.isTerminal ? "terminal" : "non-terminal")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                TaskProgressRow(
                                    task: TaskPreview.snapshot(for: phase),
                                    onCancel: { _ in },
                                    onResume: { _ in },
                                    style: .gallery,
                                )
                                .equatable()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(Dimensions.Layout.section)
            }
        }
    }

    #Preview("Task state gallery") {
        TaskStateGallery()
            .frame(width: 420)
    }
#endif
