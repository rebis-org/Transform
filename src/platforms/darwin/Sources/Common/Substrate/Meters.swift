import Macros

extension Duration {
    public var secondsValue: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

public final class Meters: Sendable {
    public static let maximumDistinctNames = 512

    fileprivate struct Row: Sendable {
        var count: Int64?
        var timing: Samples?
    }

    fileprivate struct State: Sendable {
        var rows: [String: Row] = [:]
        var refusedNames = 0

        mutating func update(_ name: String, _ body: (inout Row) -> Void) {
            if var row = rows[name] {
                body(&row)
                rows[name] = row
                return
            }
            guard rows.count < Meters.maximumDistinctNames else {
                refusedNames += 1
                return
            }

            var row = Row()
            body(&row)
            rows[name] = row
        }
    }

    private let store = Locked(State())

    public init() {}

    public func counter(_ name: String) -> Counter {
        Counter(store: store, name: name)
    }

    public func timer(_ name: String) -> Timer {
        Timer(store: store, name: name)
    }

    public func snapshot() -> MetersSnapshot {
        store.withLock { state in
            var counters: [MetersSnapshot.Counter] = []
            var timers: [MetersSnapshot.Timer] = []
            for name in state.rows.keys.sorted() {
                guard let row = state.rows[name] else { continue }

                if let value = row.count {
                    counters.append(MetersSnapshot.Counter(name: name, value: value))
                }
                if let timing = row.timing {
                    timers.append(MetersSnapshot.Timer(
                        name: name,
                        count: timing.count,
                        totalSeconds: timing.totalSeconds,
                        minimumSeconds: timing.minimumSeconds,
                        maximumSeconds: timing.maximumSeconds,
                    ))
                }
            }
            return MetersSnapshot(
                counters: counters,
                timers: timers,
                refusedNames: state.refusedNames,
            )
        }
    }

    public struct Counter: Sendable {
        fileprivate let store: Locked<State>
        fileprivate let name: String

        public func increment(by amount: Int64 = 1) {
            store.withLock { state in
                state.update(name) { row in
                    let (sum, overflow) = (row.count ?? 0).addingReportingOverflow(amount)
                    row.count = overflow ? (amount > 0 ? .max : .min) : sum
                }
            }
        }
    }

    public struct Timer: Sendable {
        fileprivate let store: Locked<State>
        fileprivate let name: String

        public func record(_ duration: Duration) {
            record(seconds: duration.secondsValue)
        }

        public func record(seconds: Double) {
            guard seconds.isFinite, seconds >= 0 else { return }

            store.withLock { state in
                state.update(name) { row in
                    var timing = row.timing ?? Samples()
                    timing.record(seconds)
                    row.timing = timing
                }
            }
        }
    }

    fileprivate struct Samples: Sendable {
        var count = 0
        var totalSeconds = 0.0
        var minimumSeconds = Double.infinity
        var maximumSeconds = 0.0

        mutating func record(_ seconds: Double) {
            count += 1
            totalSeconds += seconds
            minimumSeconds = min(minimumSeconds, seconds)
            maximumSeconds = max(maximumSeconds, seconds)
        }
    }
}

@MemberwiseInit
public struct MetersSnapshot: Sendable, Codable {
    public struct Counter: Sendable, Codable, Equatable {
        public let name: String
        public let value: Int64
    }

    public struct Timer: Sendable, Codable, Equatable {
        public let name: String
        public let count: Int
        public let totalSeconds: Double
        public let minimumSeconds: Double
        public let maximumSeconds: Double
    }

    public var counters: [Counter] = []
    public var timers: [Timer] = []
    public var refusedNames: Int = 0
}

public enum AccountOutcome: String, Sendable, Codable {
    case ok = "ok"
    case failed = "failed"
    case cancelled = "cancelled"
}

@MemberwiseInit
public struct OperationAccount: Sendable, Codable, Equatable {
    public let id: String
    public let name: String
    public let seconds: Double
    public let bytes: Int64
    public let outcome: AccountOutcome
}

public final class Ledger: Sendable {
    public static let historyLimit = 100

    private let store = Locked([OperationAccount]())
    private let meters: Meters

    public init(meters: Meters = Meters()) {
        self.meters = meters
    }

    public func close(_ account: OperationAccount) {
        store.withLock { history in
            history.append(account)
            if history.count > Self.historyLimit {
                history.removeFirst(history.count - Self.historyLimit)
            }
        }
        meters.counter("operations.\(account.name).\(account.outcome.rawValue)").increment()
        meters.counter("operations.\(account.name).bytes").increment(by: account.bytes)
        meters.timer("operations.\(account.name).seconds").record(seconds: account.seconds)
    }

    public func history() -> [OperationAccount] {
        store.withLock { $0 }
    }
}

@MemberwiseInit
public struct EventCensus: Sendable, Codable {
    public static let maximumNames = 256

    public var emitted: Int = 0
    public var errors: Int = 0
    public var byLevel: [String: Int] = [:]
    public var byCategory: [String: Int] = [:]
    public var byName: [String: Int] = [:]
    public var refusedNames: Int = 0

    mutating func count(_ event: Event, category: LogCategory) {
        emitted += 1
        if event.level >= .error {
            errors += 1
        }
        byLevel[event.level.rawValue, default: 0] += 1
        byCategory[category.rawValue, default: 0] += 1
        if byName[event.name] != nil {
            byName[event.name, default: 0] += 1
        } else if byName.count < Self.maximumNames {
            byName[event.name] = 1
        } else {
            refusedNames += 1
        }
    }
}

@MemberwiseInit
public struct Statistics: Sendable, Codable {
    public let meters: MetersSnapshot
    public let events: EventCensus
    public var operations: [OperationAccount] = []
}
