import Foundation
import Macros
import ModsABI
import Synchronization

@MemberwiseInit(access: "package")
package final class ModsCall: Sendable {
    private struct State: Sendable {
        var tripped = false
        var stopped = false
        var observers: [UInt64: @Sendable () -> Void] = [:]
        var nextObserver: UInt64 = 1
    }

    package let id: Int
    package let deadline: Double
    private let state: Mutex<State> = Mutex(State())

    package var isTripped: Bool {
        state.withLock { $0.tripped }
    }

    package func observe(_ observer: @escaping @Sendable () -> Void) -> (id: UInt64, tripped: Bool) {
        state.withLock { state in
            let id = state.nextObserver
            state.nextObserver += 1
            state.observers[id] = observer
            return (id, state.tripped)
        }
    }

    package func takeStopped() -> Bool {
        state.withLock { state in
            guard state.stopped else { return false }

            state.stopped = false
            return true
        }
    }

    package func unobserve(_ id: UInt64) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }

    package func stop() -> [@Sendable () -> Void] {
        state.withLock { state in
            guard !state.stopped else { return [] }

            state.stopped = true
            state.tripped = true
            return Array(state.observers.values)
        }
    }
}

final class ModsFrameChannel: Sendable {
    private struct State: Sendable {
        var frames: [ModsFrameRead] = []
        var bytes = 0
        var closed = false
    }

    private static let byteLimit = ModsWire.maxPayloadBytes * 2

    private let condition = NSCondition()
    private let state = Mutex(State())

    func push(_ read: ModsFrameRead) {
        state.withLock { state in
            guard !state.closed else { return }

            switch read {
            case let .frame(_, payload):
                let next = state.bytes + payload.count
                guard next <= Self.byteLimit else {
                    state.frames.removeAll(keepingCapacity: false)
                    state.bytes = 0
                    state.frames.append(.refused(.resourceLimit, "The frame queue exceeds its bound."))
                    state.closed = true
                    return
                }

                state.bytes = next
                state.frames.append(read)

            case .end, .refused:
                state.frames.append(read)
                state.closed = true
            }
        }
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    func take(matching accept: (ModsFrameRead) -> Bool) -> ModsFrameRead {
        take(matching: accept, until: .infinity) ?? .end
    }

    func take(matching accept: (ModsFrameRead) -> Bool, until deadline: TimeInterval) -> ModsFrameRead? {
        condition.lock()
        defer { condition.unlock() }

        while true {
            if let frame = state.withLock({ state -> ModsFrameRead? in
                guard let index = state.frames.firstIndex(where: accept) else { return nil }

                let frame = state.frames.remove(at: index)
                state.bytes -= Self.payloadBytes(frame)
                return frame
            }) {
                return frame
            }
            if state.withLock({ $0.closed }) { return .end }

            if deadline.isInfinite {
                condition.wait()
                continue
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }

            condition.wait(until: Date(timeIntervalSinceNow: remaining))
        }
    }

    private static func payloadBytes(_ read: ModsFrameRead) -> Int {
        guard case let .frame(_, payload) = read else { return 0 }

        return payload.count
    }
}

final class FrameReader {
    private let cancellation: ModsCancellation
    private let input: FileHandle
    private var backlog: [ModsFrameRead] = []
    private var channel: ModsFrameChannel?

    init(input: FileHandle, cancellation: ModsCancellation) {
        self.input = input
        self.cancellation = cancellation
    }

    func start() {
        let channel = ModsFrameChannel()
        self.channel = channel
        let cancellation = cancellation
        let input = input
        let reader = Thread {
            while true {
                let read = ModsFrame.read(from: input)
                if case let .frame(kind, payload) = read, kind == .cancel {
                    cancellation.cancel(frame: payload)
                }
                channel.push(read)
                switch read {
                case .frame:
                    continue

                case .end, .refused:
                    return
                }
            }
        }
        reader.name = "mods.frames"
        reader.start()
    }

    func take(matching accept: (ModsFrameRead) -> Bool, until deadline: TimeInterval) -> ModsFrameRead? {
        if let channel { return channel.take(matching: accept, until: deadline) }

        while true {
            if let index = backlog.firstIndex(where: accept) {
                return backlog.remove(at: index)
            }
            let read = ModsFrame.read(from: input)
            switch read {
            case .frame where !accept(read):
                backlog.append(read)

            case .end, .frame, .refused:
                return read
            }
        }
    }
}
