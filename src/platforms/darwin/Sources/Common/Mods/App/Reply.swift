import Substrate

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

final class ModsReplyGate<Value: Sendable>: Sendable {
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
