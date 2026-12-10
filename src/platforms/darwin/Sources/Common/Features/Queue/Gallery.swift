import Design
import Shared
import SwiftUI

#if DEBUG
    struct TaskStateGallery: View {
        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Dimensions.Layout.section) {
                    ForEach(TaskPhase.allCases, id: \.self) { phase in
                        screen(for: phase)
                    }
                }
                .padding(Dimensions.Layout.section)
            }
        }

        private func screen(for phase: TaskPhase) -> some View {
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
                        showsPhaseIcon: true,
                    )
                    .equatable()

                    Divider()

                    VStack(alignment: .leading, spacing: Dimensions.Layout.small) {
                        Text(verbatim: "Events")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        ForEach(TaskTransition.Event.allCases, id: \.self) { event in
                            HStack {
                                Text(verbatim: "\(event)")
                                    .font(.caption.monospaced())
                                Spacer()
                                Text(verbatim: Self.outcome(phase, event))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private static func outcome(_ phase: TaskPhase, _ event: TaskTransition.Event) -> String {
            guard let next = TaskTransition.nextPhase(for: phase, event: event) else {
                return "→ no edge"
            }

            return "→ \(next.rawValue) (\(next.isTerminal ? "terminal" : "non-terminal"))"
        }
    }

    #Preview("Task state gallery") {
        TaskStateGallery()
            .frame(width: 420)
    }
#endif
