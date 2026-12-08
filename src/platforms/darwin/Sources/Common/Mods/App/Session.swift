public import ModsABI
import Substrate

public enum ModsLinkEvent: Sendable {
    case frame(ModsFrameKind, [UInt8])
    case failed(ModsSessionError)
}

public protocol ModsLink: Sendable {
    func open() async throws(ModsSessionError) -> AsyncStream<ModsLinkEvent>
    func send(_ kind: ModsFrameKind, payload: [UInt8]) async -> Bool
    func abort() async
    func close() async
}

public actor ModsSession: ModsTransport {
    private enum Phase {
        case idle
        case starting
        case running
        case ended
    }

    private let link: any ModsLink
    private let settleHook: (@Sendable () async -> Void)?
    private var phase = Phase.idle
    private var exchange: ModsExchange?
    private var handler: ModsHostcallHandler = ModsHostcall.unsupported
    private var pump: Task<Void, Never>?
    private var startTask: Task<Void, any Error>?
    private var linkClosed = false

    public init(link: any ModsLink, settle: (@Sendable () async -> Void)? = nil) {
        self.link = link
        settleHook = settle
    }

    public func start() async throws(ModsSessionError) {
        if let startTask {
            do {
                try await startTask.value
            } catch let error as ModsSessionError {
                throw error
            } catch {
                throw .launchFailed(String(describing: error))
            }
            return
        }

        let task = OwnedTask.start { try await self.open() }
        startTask = task
        do {
            try await task.value
        } catch let error as ModsSessionError {
            startTask = nil
            throw error
        } catch {
            startTask = nil
            throw .launchFailed(String(describing: error))
        }
    }

    public func setHostcallHandler(_ handler: @escaping ModsHostcallHandler) async {
        self.handler = handler
        await exchange?.setHostcallHandler(handler)
    }

    public func request(
        _ request: ModsRequest,
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        guard phase == .running, let exchange else { throw .notRunning }

        return try await exchange.request(request, deadline: deadline)
    }

    public func stream(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        guard phase == .running, let exchange else { throw .notRunning }

        return try await exchange.stream(request, frames: frames, deadline: deadline)
    }

    public func shutdown() async {
        guard !linkClosed else { return }

        linkClosed = true
        let wasRunning = phase == .running
        phase = .ended
        if wasRunning, let exchange {
            _ = try? await exchange.request(ModsControlRequest.shutdown, deadline: .milliseconds(500))
        }
        await exchange?.terminate(.notRunning)
        pump?.cancel()
        pump = nil
        await link.close()
    }

    func settleTermination() async {
        await settleHook?()
    }

    private func open() async throws(ModsSessionError) {
        guard phase == .idle else { throw .notRunning }

        phase = .starting
        let exchange = ModsExchange(
            send: { [link] kind, payload in await link.send(kind, payload: payload) },
            hostcallHandler: handler,
        )
        self.exchange = exchange
        await exchange.setDeadlineObserver { [weak self] in
            await self?.abort()
        }

        do {
            let events = try await link.open()
            phase = .running
            pump = OwnedTask.run { [weak self] in await self?.consume(events) }
        } catch {
            phase = .ended
            linkClosed = true
            self.exchange = nil
            await link.close()
            throw error
        }
    }

    private func consume(_ events: AsyncStream<ModsLinkEvent>) async {
        for await event in events {
            switch event {
            case let .frame(kind, payload):
                await exchange?.receive(kind, payload: payload)

            case let .failed(error):
                await exchange?.terminate(error)
                phase = .ended
            }
        }
    }

    private func abort() async {
        phase = .ended
        await link.abort()
    }
}

enum ModsOpen {
    static func reply<Value: Sendable>(
        timeout: Duration,
        _ register: (@escaping @Sendable (Value) -> Void) -> Void,
    ) async throws(ModsSessionError) -> Value {
        let gate = ModsReplyGate<Value>()
        let timer = OwnedTask.run(priority: .utility) {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            gate.fail(.timeout)
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
                register { value in
                    timer.cancel()
                    gate.succeed(value)
                }
            }
        } onCancel: {
            timer.cancel()
            gate.fail(.cancelled)
        }

        return try result.get()
    }
}

private final class ModsReplyGate<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<Result<Value, ModsSessionError>, Never>?
        var terminal: Result<Value, ModsSessionError>?
    }

    private let state = Locked(State())

    func install(_ continuation: CheckedContinuation<Result<Value, ModsSessionError>, Never>) {
        let terminal = state.withLock { state -> Result<Value, ModsSessionError>? in
            guard state.terminal == nil else { return state.terminal }

            state.continuation = continuation
            return nil
        }
        if let terminal {
            continuation.resume(returning: terminal)
        }
    }

    func succeed(_ value: Value) {
        finish(.success(value))
    }

    func fail(_ error: ModsSessionError) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Value, ModsSessionError>) {
        let continuation = state.withLock { state -> CheckedContinuation<Result<Value, ModsSessionError>, Never>? in
            guard state.terminal == nil else { return nil }

            state.terminal = result
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(returning: result)
    }
}
