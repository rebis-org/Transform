import Backend
import Charts
import Design
import Shared
import SwiftUI

struct ThroughputPoint: Identifiable, Equatable {
    let date: Date
    let bytesPerSecond: Double

    var id: Date { date }
}

enum ThroughputSeries {
    static func points(from samples: [ProgressSample], maxBins: Int) -> [ThroughputPoint] {
        guard samples.count > 1 else { return [] }

        var points: [ThroughputPoint] = []
        points.reserveCapacity(samples.count - 1)

        for (previous, current) in zip(samples, samples.dropFirst()) {
            let seconds = current.date.timeIntervalSince(previous.date)
            guard seconds > 0, current.bytesProcessed >= previous.bytesProcessed else { continue }

            let transferred = current.bytesProcessed &- previous.bytesProcessed
            points.append(
                ThroughputPoint(
                    date: current.date,
                    bytesPerSecond: Double(transferred) / seconds,
                ),
            )
        }

        return binned(points, maxBins: maxBins)
    }

    static func binned(_ points: [ThroughputPoint], maxBins: Int) -> [ThroughputPoint] {
        guard points.count > maxBins, maxBins > 1,
              let first = points.first, let last = points.last else { return points }

        let bins = DateBins(range: first.date ... last.date, desiredCount: maxBins)
        guard let upperDate = bins.thresholds.last else { return points }

        var peaks: [Int: ThroughputPoint] = [:]

        for point in points {
            let date = min(point.date, upperDate)
            let index = bins.index(for: date)
            guard index >= 0, index < bins.count else { continue }
            guard let held = peaks[index] else {
                peaks[index] = point
                continue
            }
            guard point.bytesPerSecond > held.bytesPerSecond else { continue }

            peaks[index] = point
        }

        return peaks.keys.sorted().compactMap { peaks[$0] }
    }
}

extension TaskProgressSnapshot {
    func throughputChart(sampleCount: Int?) -> ThroughputChart? {
        guard let sampleCount, samples.count > 1 else { return nil }

        return ThroughputChart(samples: samples, sampleCount: sampleCount)
    }
}

struct ThroughputChart: View {
    let samples: [ProgressSample]
    let sampleCount: Int

    var body: some View {
        let points = ThroughputSeries.points(from: samples, maxBins: sampleCount)

        return Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("queue.time", point.date),
                    y: .value("queue.bytesPerSecond", point.bytesPerSecond),
                )
                .foregroundStyle(
                    LinearGradient(
                        stops: [
                            .init(color: Color.accentColor.opacity(0.22), location: 0),
                            .init(color: Color.accentColor.opacity(0.1925), location: 0.25),
                            .init(color: Color.accentColor.opacity(0.11), location: 0.5),
                            .init(color: Color.accentColor.opacity(0.0275), location: 0.75),
                            .init(color: Color.accentColor.opacity(0), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom,
                    ),
                )
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("queue.time", point.date),
                    y: .value("queue.bytesPerSecond", point.bytesPerSecond),
                )
                .interpolationMethod(.monotone)
            }

            if let latest = points.last {
                PointMark(
                    x: .value("queue.time", latest.date),
                    y: .value("queue.bytesPerSecond", latest.bytesPerSecond),
                )
                .symbolSize(18)
                .foregroundStyle(Color.accentColor)
            }

            RuleMark(y: .value("queue.average", average(points)))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(.secondary)
        }
        .chartYScale(domain: 0 ... ceiling(points))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .accessibilityLabel(#localized("queue.throughputChart"))
        .accessibilityValue(summary(points))
    }

    private func ceiling(_ points: [ThroughputPoint]) -> Double {
        max(points.map(\.bytesPerSecond).max() ?? 0, 1) * 1.1
    }

    private func average(_ points: [ThroughputPoint]) -> Double {
        guard !points.isEmpty else { return 0 }

        return points.reduce(0) { $0 + $1.bytesPerSecond } / Double(points.count)
    }

    private func summary(_ points: [ThroughputPoint]) -> String {
        guard let first = points.first, let last = points.last, last.date > first.date else {
            return ""
        }

        let duration = Duration.seconds(first.date.distance(to: last.date))
        let bytesText = Formatting.byteCount(samples.last?.bytesProcessed ?? 0)
        let durationText = Formatting.duration(
            duration,
            allowedUnits: [.seconds, .minutes, .hours],
            width: .abbreviated,
        )
        return #localized("queue.chartSummary", bytesText, durationText)
    }
}
