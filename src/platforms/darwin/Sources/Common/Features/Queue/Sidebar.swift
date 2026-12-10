package import Shared
package import SwiftUI
import Backend
import Design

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
                            showsPhaseIcon: true,
                            percentageFont: .caption.monospacedDigit(),
                            detailLayout: .stack,
                            showsSwipeActions: true,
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
            if let inspecting, let task = tasks.first(where: { $0.id == inspecting }) {
                TaskDetailsSheet(task: task, chartSampleCount: chartSampleCount) {
                    self.inspecting = nil
                }
            }
        }
        .padding(Dimensions.Card.sidebarMargin)
        .accessibilityIdentifier("home.taskCenter")
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var sheetPresented: Binding<Bool> {
        Binding(
            get: { inspecting.map { id in tasks.contains { $0.id == id } } ?? false },
            set: { presented in
                if !presented {
                    inspecting = nil
                }
            },
        )
    }
}
