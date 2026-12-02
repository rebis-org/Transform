public import Foundation
import Darwin
import Macros
import Substrate

@MemberwiseInit
public struct ClockInstant: InstantProtocol, Sendable {
    public var offset: Duration

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.offset < rhs.offset
    }

    public func advanced(by duration: Duration) -> Self {
        Self(offset: offset + duration)
    }

    public func duration(to other: Self) -> Duration {
        other.offset - offset
    }
}

@Client
public struct ClockClient: Sendable {
    public var now: @Sendable () -> ClockInstant
    public var sleep: @Sendable (_ duration: Duration) async throws -> Void

    public static func offset(_ clock: OffsetClock) -> Self {
        Self(
            now: { clock.now },
            sleep: { try await clock.sleep(for: $0) },
        )
    }
}

extension ClockClient {
    public static let liveValue: Self = {
        let epoch = SystemUptime.nanoseconds
        return Self(
            now: { ClockInstant(offset: .nanoseconds(SystemUptime.nanoseconds - epoch)) },
            sleep: { try await ContinuousClock().sleep(for: $0) },
        )
    }()

    public static var testValue: Self {
        .offset(OffsetClock())
    }
}

private enum SystemUptime {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        let status = unsafe mach_timebase_info(&info)
        if status != KERN_SUCCESS { return (1, 1) }

        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static var nanoseconds: Int64 {
        let ticks = mach_continuous_time()
        let (numer, denom) = timebase
        if numer == denom { return Int64(clamping: ticks) }

        let (high, low) = ticks.multipliedFullWidth(by: numer)
        guard high < denom else { return .max }

        return Int64(clamping: denom.dividingFullWidth((high: high, low: low)).quotient)
    }
}

public final class OffsetClock: Sendable {
    private struct Sleeper: Sendable {
        var id: UInt64
        var deadline: ClockInstant
        var continuation: CheckedContinuation<Void, CancellationError>
    }

    private struct State: Sendable {
        var now = ClockInstant(offset: .zero)
        var nextID: UInt64 = 0
        var sleepers: [Sleeper] = []
    }

    private let state = Locked<State>(State())

    public init() {}

    public var now: ClockInstant {
        state.withLock { $0.now }
    }

    public var pendingSleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    public func advance(by duration: Duration) {
        let due = state.withLock { state -> [Sleeper] in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.deadline <= state.now }
            state.sleepers.removeAll { $0.deadline <= state.now }
            return due
        }
        for sleeper in due {
            sleeper.continuation.resume()
        }
    }

    public func sleep(for duration: Duration) async throws(CancellationError) {
        let deadline = now.advanced(by: duration)
        guard deadline > now else { return }

        let id = state.withLock { state -> UInt64 in
            defer { state.nextID += 1 }
            return state.nextID
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, CancellationError>) in
                    let alreadyDue: Bool = state.withLock { state -> Bool in
                        if deadline <= state.now { return true }

                        state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                        return false
                    }
                    if alreadyDue {
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume()
                        }
                        return
                    }

                    if Task.isCancelled {
                        let removed = state.withLock { state -> CheckedContinuation<Void, CancellationError>? in
                            guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }

                            return state.sleepers.remove(at: index).continuation
                        }
                        removed?.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                let continuation = state.withLock { state -> CheckedContinuation<Void, CancellationError>? in
                    guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }

                    return state.sleepers.remove(at: index).continuation
                }
                continuation?.resume(throwing: CancellationError())
            }
        } catch {
            throw CancellationError()
        }
    }

    deinit {
        let stranded = state.withLock { state -> [Sleeper] in
            let stranded = state.sleepers
            state.sleepers.removeAll()
            return stranded
        }
        for sleeper in stranded {
            sleeper.continuation.resume(throwing: CancellationError())
        }
    }
}

@Client
public struct UUIDClient: Sendable {
    public var generate: @Sendable () -> UUID = { UUID() }
}

extension UUIDClient {
    public static let liveValue = Self()

    public static var testValue: Self {
        let counter = Locked<UInt64>(0)
        return Self {
            let value = counter.withLock { current -> UInt64 in
                current += 1
                return current
            }
            return UUID(uuid: (
                0, 0, 0, 0, 0, 0, 0, 0,
                UInt8((value >> 40) & 0xFF),
                UInt8((value >> 32) & 0xFF),
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
                0, 0,
            ))
        }
    }
}
