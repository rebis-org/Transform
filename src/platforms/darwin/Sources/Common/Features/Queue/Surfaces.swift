public import Backend
public import Shared
public import SwiftUI
import Design
import Macros
#if canImport(AppKit)
    import AppKit
#endif

public enum TaskHUDWidth: Sendable {
    case regular
    case compact
}

@MemberwiseInit
public struct TaskProgressHUD: View {
    public let tasks: KeyedArray<TaskProgressSnapshot>
    public var showsHeader: Bool = true
    public var showsSurface: Bool = true
    public let showsThroughputChart: Bool
    public let sampleCount: Int
    public let onCancel: (TaskProgressSnapshot.ID) -> Void
    public let onResume: (TaskProgressSnapshot.ID) -> Void
    public let onDismiss: (() -> Void)?
    public var onRowsHeightChange: (@MainActor (CGFloat) -> Void)?

    public var width: TaskHUDWidth = .regular

    public var body: some View {
        surface(content)
            .onPreferenceChange(HUDContentHeightKey.self) { height in
                guard height > 0 else { return }

                MainActor.assumeIsolated { onRowsHeightChange?(height) }
            }
            .accessibilityIdentifier("home.hud")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                header
                    .padding(.horizontal, Dimensions.Layout.section)
                    .padding(.vertical, Dimensions.Layout.spacious)

                Divider()
            }

            ScrollView {
                rows
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
        .frame(
            minWidth: width == .regular ? Dimensions.HUD.minWidth : 0,
            maxWidth: width == .regular ? Dimensions.HUD.maxWidth : .infinity,
            alignment: .leading,
        )
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.section) {
            ForEach(tasks) { task in
                TaskProgressRow(
                    task: task,
                    onCancel: onCancel,
                    onResume: onResume,
                    style: .panel,
                    chartSampleCount: showsThroughputChart ? sampleCount : nil,
                )
                .equatable()
            }
        }
        .padding(Dimensions.Layout.section)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: HUDContentHeightKey.self, value: proxy.size.height)
            }
        }
    }

    @ContentBuilder
    private func surface(_ content: some View) -> some View {
        if showsSurface {
            content
                .glassSurface(in: RoundedRectangle(cornerRadius: Dimensions.Radius.control))
                .clipShape(RoundedRectangle(cornerRadius: Dimensions.Radius.control))
                .shadow(
                    color: shadowColor.opacity(Motion.modalShadowOpacity),
                    radius: Motion.modalShadowRadius,
                    x: 0,
                    y: 0,
                )
        } else {
            content
        }
    }

    private var shadowColor: Color {
        #if canImport(AppKit)
            Color(nsColor: .shadowColor)
        #else
            .black
        #endif
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(#localized("queue.taskCenter"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            Text(runningTasksLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(runningTasksLabel)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(#localized("common.close"))
                .padding(.leading, Dimensions.Layout.base)
            }
        }
    }

    private var runningTasksLabel: String {
        #localized("queue.tasksRunning", tasks.filter(\.isActive).count)
    }
}

private struct HUDContentHeightKey: SwiftUI.PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

package struct TaskCenterSection<Trailing: View>: View {
    let tasks: KeyedArray<TaskProgressSnapshot>
    let onCancel: (TaskProgressSnapshot.ID) -> Void
    let onResume: (TaskProgressSnapshot.ID) -> Void
    let onClearHistory: () -> Void
    @ContentBuilder var headerTrailing: () -> Trailing
    var confirmationPending = false
    var showsCompletionFeedback = true
    var chartSampleCount: Int?
    var cardSurface: Color = WorkbenchCard<EmptyView>.defaultSurface

    var requestedInspection: TaskProgressSnapshot.ID?
    var onInspectionHandled: () -> Void = {}
    @State private var confirmsClear = false
    @State private var inspecting: TaskProgressSnapshot.ID?

    package init(
        tasks: KeyedArray<TaskProgressSnapshot>,
        onCancel: @escaping (TaskProgressSnapshot.ID) -> Void,
        onResume: @escaping (TaskProgressSnapshot.ID) -> Void,
        onClearHistory: @escaping () -> Void = {},
        @ContentBuilder headerTrailing: @escaping () -> Trailing = { EmptyView() },
        confirmationPending: Bool = false,
        showsCompletionFeedback: Bool = true,
        chartSampleCount: Int? = nil,
        cardSurface: Color = WorkbenchCard<EmptyView>.defaultSurface,
        requestedInspection: TaskProgressSnapshot.ID? = nil,
        onInspectionHandled: @escaping () -> Void = {},
    ) {
        self.tasks = tasks
        self.onCancel = onCancel
        self.onResume = onResume
        self.onClearHistory = onClearHistory
        self.headerTrailing = headerTrailing
        self.confirmationPending = confirmationPending
        self.showsCompletionFeedback = showsCompletionFeedback
        self.chartSampleCount = chartSampleCount
        self.cardSurface = cardSurface
        self.requestedInspection = requestedInspection
        self.onInspectionHandled = onInspectionHandled
    }

    private var showsClear: Bool {
        tasks.contains(where: \.isTerminal)
    }

    package var body: some View {
        WorkbenchCard(surface: cardSurface) {
            VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                CardHeader(#localized("queue.taskCenter"), systemImage: "list.bullet") {
                    headerTrailing()
                    if showsClear {
                        Button(#localized("common.clear")) {
                            confirmsClear = true
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("home.clearTasks")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                .alert(#localized("task.clearHistoryTitle"), isPresented: $confirmsClear) {
                    Button(#localized("common.clear"), role: .destructive) {
                        onClearHistory()
                    }
                    .accessibilityIdentifier("home.clearTasks.confirm")
                    Button(#localized("common.cancel"), role: .cancel) {}
                        .accessibilityIdentifier("home.clearTasks.cancel")
                } message: {
                    Text(#localized("task.clearHistoryMessage"))
                }

                if tasks.isEmpty {
                    EmptyState(title: #localized("queue.backgroundTasks"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(tasks) { task in
                        TaskProgressRow(
                            task: task,
                            onCancel: onCancel,
                            onResume: onResume,
                            onInspect: { inspected in inspecting = inspected },
                            style: .card,
                            confirmationPending: confirmationPending,
                            showsCompletionFeedback: showsCompletionFeedback,
                        )
                        .equatable()
                        .animation(
                            Motion.stagger(index: tasks.firstIndex { $0.id == task.id } ?? 0)
                                .respectingReduceMotion,
                            value: task.phase,
                        )
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .sheet(isPresented: sheetPresented) {
            if let activeInspection, let task = tasks.first(where: { $0.id == activeInspection }) {
                TaskDetailsSheet(task: task, chartSampleCount: chartSampleCount) {
                    closeInspection()
                }
            }
        }
        .padding(Dimensions.Card.sidebarMargin)
        .accessibilityIdentifier("home.taskCenter")
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var activeInspection: TaskProgressSnapshot.ID? {
        inspecting ?? requestedInspection
    }

    private var sheetPresented: Binding<Bool> {
        Binding(
            get: { activeInspection.map { id in tasks.contains { $0.id == id } } ?? false },
            set: { presented in
                if !presented {
                    closeInspection()
                }
            },
        )
    }

    private func closeInspection() {
        inspecting = nil
        onInspectionHandled()
    }
}

struct TaskDetailsSheet: View {
    let task: TaskProgressSnapshot
    var chartSampleCount: Int?
    let onClose: () -> Void

    var body: some View {
        let presentation = TaskPresentation(task: task)
        VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
            VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                Text(presentation.title)
                    .font(.headline)
                Text(presentation.phaseTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            if let chart = task.throughputChart(sampleCount: chartSampleCount) {
                chart
                    .frame(height: Dimensions.Chart.throughputHeight)
                    .accessibilityIdentifier("queue.task.details.chart")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Dimensions.Layout.medium) {
                    ForEach(presentation.detailFields) { field in
                        VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                            Text(#localized(field.labelKey))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(field.value)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, Dimensions.Layout.small)
            }
            .frame(maxHeight: Dimensions.TaskDetails.bodyHeight)

            HStack {
                Spacer(minLength: 0)
                Button(#localized("common.done")) {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Dimensions.Layout.sheet)
        #if canImport(AppKit)
            .frame(width: Dimensions.TaskDetails.width)
        #else
            .frame(maxWidth: .infinity)
        #endif
            .accessibilityIdentifier("queue.task.details")
    }
}

#if canImport(AppKit)
    @MainActor
    package final class DockProgressController {
        package static let shared = DockProgressController()

        private static let canvasSize = NSSize(width: 128, height: 128)

        private var renderedPercent: Int?
        private let tileView = NSImageView()
        private var systemProgressMirror: Any?

        private init() {}

        nonisolated private static func clamped01(_ fraction: Double) -> Double {
            min(max(fraction, 0), 1)
        }

        package func update(for tasks: [TaskProgressSnapshot]) {
            guard let percent = Self.renderKey(for: tasks) else {
                reset()
                return
            }

            if #available(macOS 27.0, *) {
                let active = tasks.filter { $0.isActive && $0.fractionCompleted != nil }
                let mirror = (systemProgressMirror as? SystemProgressMirror) ?? SystemProgressMirror()
                systemProgressMirror = mirror
                mirror.update(for: active)
            } else {
                render(percent: percent)
            }
        }

        package static func renderKey(for tasks: [TaskProgressSnapshot]) -> Int? {
            let determinate = tasks.filter { $0.isActive && $0.fractionCompleted != nil }
            guard !determinate.isEmpty else { return nil }

            return Int((clamped01(aggregateFraction(for: determinate)) * 100).rounded())
        }

        func reset() {
            renderedPercent = nil
            systemProgressMirror = nil
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.display()
        }

        @available(macOS 27.0, *)
        private final class SystemProgressMirror {
            private var manager: ProgressManager?
            private var taskProgress: [TaskID: ProgressManager] = [:]

            func update(for running: [TaskProgressSnapshot]) {
                let manager = manager ?? ProgressManager(totalCount: nil)
                self.manager = manager

                let runningIDs = Set(running.map(\.id))
                taskProgress = taskProgress.filter { runningIDs.contains($0.key) }
                for task in running where taskProgress[task.id] == nil {
                    let child = manager.subprogress(assigningCount: 1_000).start(totalCount: 1_000)
                    taskProgress[task.id] = child
                }
                for task in running {
                    guard let fraction = task.fractionCompleted,
                          let child = taskProgress[task.id]
                    else {
                        continue
                    }

                    manager.assign(
                        count: Int((DockProgressController.clamped01(fraction) * 1_000).rounded()),
                        to: child.reporter,
                    )
                }
            }
        }

        private static func aggregateFraction(for tasks: [TaskProgressSnapshot]) -> Double {
            let unitCount: Int64 = 100
            let root = Progress(totalUnitCount: unitCount * Int64(tasks.count))
            for task in tasks {
                let child = Progress(totalUnitCount: unitCount)
                if let fraction = task.fractionCompleted {
                    child.completedUnitCount = Int64((clamped01(fraction) * Double(unitCount)).rounded())
                }
                root.addChild(child, withPendingUnitCount: unitCount)
            }
            return root.fractionCompleted
        }

        private func render(percent: Int) {
            guard percent != renderedPercent else { return }

            renderedPercent = percent
            tileView.image = makeTileImage(fraction: Double(percent) / 100)
            NSApp.dockTile.contentView = tileView
            NSApp.dockTile.display()
        }

        private func makeTileImage(fraction: Double) -> NSImage {
            let size = Self.canvasSize
            let bounds = NSRect(origin: .zero, size: size)
            let image = NSImage(size: size)

            image.lockFocus()
            NSApp.applicationIconImage?.draw(in: bounds)
            Self.drawProgressBar(in: bounds, fraction: fraction)
            image.unlockFocus()

            return image
        }

        private static func drawProgressBar(in bounds: NSRect, fraction: Double) {
            let barHeight = bounds.height * 0.17
            let horizontalInset = bounds.width * 0.17
            let track = NSRect(
                x: horizontalInset,
                y: bounds.height * 0.14,
                width: bounds.width - horizontalInset * 2,
                height: barHeight,
            )
            let radius = barHeight / 2

            NSGraphicsContext.current?.saveGraphicsState()
            defer { NSGraphicsContext.current?.restoreGraphicsState() }

            let trackPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
            Self.trackFillColor.setFill()
            trackPath.fill()
            Self.trackStrokeColor.setStroke()
            trackPath.lineWidth = 1
            trackPath.stroke()

            let progress = Self.clamped01(fraction)
            guard progress > 0 else { return }

            let inset = track.insetBy(dx: 2.5, dy: 2.5)
            let fillWidth = max(inset.width * progress, inset.height)
            let fill = NSRect(
                x: inset.minX,
                y: inset.minY,
                width: fillWidth,
                height: inset.height,
            )
            Self.progressFillColor.setFill()
            NSBezierPath(
                roundedRect: fill,
                xRadius: inset.height / 2,
                yRadius: inset.height / 2,
            ).fill()
        }

        private static var highContrast: Bool {
            AccessibilitySettings.increasesContrast
        }

        private static var trackFillColor: NSColor {
            if highContrast {
                .labelColor.withAlphaComponent(0.6)
            } else {
                .separatorColor.withAlphaComponent(0.55)
            }
        }

        private static var trackStrokeColor: NSColor {
            if highContrast {
                .labelColor
            } else {
                .separatorColor.withAlphaComponent(0.6)
            }
        }

        private static var progressFillColor: NSColor {
            .controlAccentColor
        }
    }
#endif
