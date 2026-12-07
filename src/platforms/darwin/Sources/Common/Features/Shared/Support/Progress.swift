import Backend

enum ProgressFraction {
    static func value(processed: UInt64, total: UInt64?) -> Double? {
        guard let total, total > 0 else { return nil }

        return min(1, Double(processed) / Double(total))
    }
}

enum Throughput {
    static func bound(_ value: Int) -> Int {
        max(2, value)
    }

    static func rate(for samples: [ProgressSample], window: Int) -> ByteRate? {
        guard samples.count >= 2 else { return nil }

        let window = samples.suffix(max(2, window))
        guard let first = window.first, let last = window.last else { return nil }

        let seconds = first.timestamp.duration(to: last.timestamp).secondsValue
        guard seconds > 0, last.bytesProcessed >= first.bytesProcessed else { return nil }

        return ByteRate(bytesPerSecond: Double(last.bytesProcessed - first.bytesProcessed) / seconds)
    }
}
