public import ModsABI
import Substrate

public actor ModsExchange {
    private struct Pending {
        let timer: Task<Void, Never>
        let continuation: CheckedContinuation<Result<ModsResponse, ModsSessionError>, Never>
    }

    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private var handler: ModsHostcallHandler
    private var deadlineObserver: (@Sendable () async -> Void)?
    private var ended = false
    private let send: @Sendable (ModsFrameKind, [UInt8]) async -> Bool

    public init(
        send: @escaping @Sendable (ModsFrameKind, [UInt8]) async -> Bool,
        hostcallHandler: @escaping ModsHostcallHandler = ModsHostcall.unsupported,
    ) {
        self.send = send
        handler = hostcallHandler
    }

    public func setDeadlineObserver(_ observe: @escaping @Sendable () async -> Void) {
        deadlineObserver = observe
    }

    public func setHostcallHandler(_ handler: @escaping ModsHostcallHandler) {
        self.handler = handler
    }

    public func request(
        _ request: ModsRequest,
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        try await exchange(request, frames: [], deadline: deadline)
    }

    public func stream(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        try await exchange(request, frames: frames, deadline: deadline)
    }

    public func receive(_ kind: ModsFrameKind, payload: [UInt8]) {
        guard !ended else { return }

        switch kind {
        case .response:
            guard let tree = ModsCodec.parse(payload), let response = ModsResponse(tree) else {
                terminate(.protocolViolation("The response frame is malformed."))
                return
            }

            settle(response.id, .success(response))

        case .hostcallRequest:
            guard let tree = ModsCodec.parse(payload),
                  let request = ModsRequest(tree),
                  request.abi == ModsABI.version else {
                terminate(.protocolViolation("The hostcall frame is malformed."))
                return
            }

            let handler = handler
            let send = send
            FireAndForget.run {
                let response = await handler(request)
                let delivered = await send(.hostcallResponse, ModsCodec.emit(response.tree))
                if !delivered {
                    await self.terminate(.notRunning)
                }
            }

        case .cancel, .hostcallResponse, .request, .transferBegin, .transferChunk, .transferEnd:
            terminate(.protocolViolation("An unexpected frame kind arrived."))
        }
    }

    public func terminate(_ error: ModsSessionError) {
        guard !ended else { return }

        ended = true
        let parked = pending.values
        pending.removeAll()
        for entry in parked {
            entry.timer.cancel()
            entry.continuation.resume(returning: .failure(error))
        }
    }

    private func exchange(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        guard !ended else { throw .notRunning }

        let id = nextID
        nextID += 1
        let outgoing = ModsRequest(
            abi: request.abi,
            capability: request.capability,
            version: request.version,
            method: request.method,
            id: id,
            payload: request.payload,
        )
        var ordered: [(ModsFrameKind, [UInt8])] = [(.request, ModsCodec.emit(outgoing.tree))]
        ordered.append(contentsOf: frames)
        let sequence = ordered

        let timer = OwnedTask.run(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: deadline)
            } catch {
                return
            }
            await self?.expire(id)
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[id] = Pending(timer: timer, continuation: continuation)
                FireAndForget.run(priority: .userInitiated) { [weak self] in
                    guard let self else { return }

                    for (kind, payload) in sequence {
                        guard await write(kind, payload) else {
                            await abandon(id)
                            return
                        }
                    }
                }
            }
        } onCancel: {
            FireAndForget.run(priority: .userInitiated) { [weak self] in
                await self?.cancel(id)
            }
        }

        return try result.get()
    }

    private func write(_ kind: ModsFrameKind, _ payload: [UInt8]) async -> Bool {
        await send(kind, payload)
    }

    private func cancel(_ id: Int) async {
        guard pending[id] != nil else { return }

        _ = await write(.cancel, ModsCodec.emit(ModsCancel(id: id).tree))
        settle(id, .failure(.cancelled))
    }

    private func abandon(_ id: Int) {
        settle(id, .failure(.notRunning))
        terminate(.notRunning)
    }

    private func expire(_ id: Int) {
        guard pending[id] != nil else { return }

        Log.shared.emit(
            "mods.helper.timeout",
            category: .mods,
            level: .error,
            message: "The helper did not answer in time.",
            fields: ["id": .integer(Int64(id))],
        )
        settle(id, .failure(.timeout))
        terminate(.timeout)
        if let deadlineObserver {
            FireAndForget.run { await deadlineObserver() }
        }
    }

    private func settle(_ id: Int, _ result: Result<ModsResponse, ModsSessionError>) {
        guard let entry = pending.removeValue(forKey: id) else { return }

        entry.timer.cancel()
        entry.continuation.resume(returning: result)
    }
}
