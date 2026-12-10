import Backend
import Design
import Shared
import SwiftUI

struct TaskDetailsSheet: View {
    let task: TaskProgressSnapshot
    var chartSampleCount: Int?
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
            VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                Text(task.title)
                    .font(.headline)
                Text(phaseTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            if let chartSampleCount, task.samples.count > 1 {
                ThroughputChart(samples: task.samples, sampleCount: chartSampleCount)
                    .frame(height: Dimensions.Chart.throughputHeight)
                    .accessibilityIdentifier("queue.task.details.chart")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Dimensions.Layout.medium) {
                    if let operation = task.operation {
                        TaskDetailsField(
                            label: "common.kind",
                            value: #localized("operation.\(operation.kind.rawValue)"),
                        )
                        TaskDetailsField(
                            label: "task.field.source",
                            value: operation.sources.map(\.path).joined(separator: "\n"),
                        )
                        TaskDetailsField(
                            label: "common.destination",
                            value: operation.destination.fileSystemPath,
                        )
                    }
                    TaskDetailsField(label: "common.size", value: sizeText)
                    if let startedAt = task.startedAt {
                        TaskDetailsField(
                            label: "common.date",
                            value: Formatting.fullTimestamp(startedAt),
                        )
                    }
                    if let throughput = task.throughput {
                        TaskDetailsField(
                            label: "task.field.throughput",
                            value: throughput.formatted(),
                        )
                    }
                    if let bytes = task.dictionaryContentBytes {
                        TaskDetailsField(
                            label: "task.field.dictionary",
                            value: Formatting.byteCount(bytes),
                        )
                    }
                    if task.phase.carriesMessage, let message = task.detail, !message.isEmpty {
                        TaskDetailsField(
                            label: "task.field.message",
                            value: message,
                        )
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
        .frame(width: Dimensions.TaskDetails.width)
        .accessibilityIdentifier("queue.task.details")
    }

    private var sizeText: String {
        guard let total = task.totalBytes, total > 0 else {
            return Formatting.byteCount(task.bytesProcessed)
        }

        return #localized("task.bytesOfTotal", Formatting.byteCount(task.bytesProcessed), Formatting.byteCount(total))
    }

    private var phaseTitle: String {
        #localized(task.phase.titleKey)
    }
}

private struct TaskDetailsField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
            Text(#localized(label))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
