public import Foundation
public import ModsABI
import Macros
import Substrate

public protocol ModsTransport: Sendable {
    func start() async throws(ModsSessionError)
    func setHostcallHandler(_ handler: @escaping ModsHostcallHandler) async
    func request(_ request: ModsRequest, deadline: Duration) async throws(ModsSessionError) -> ModsResponse
    func request<Answer: ModsTypedAnswer>(
        _ request: ModsRequest,
        as: Answer.Type,
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsAnswer<Answer>
    func stream(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse
    func shutdown() async
}

@MemberwiseInit(access: "public")
public struct ModsAnswer<Value: Sendable>: Sendable {
    public let status: ModsStatus
    public let diagnostic: String?
    public let value: Value?
}

public protocol ModsTypedAnswer: Decodable, Sendable {
    static func decode(_ payload: [UInt8]) -> ModsAnswer<Self>?
}

extension ModsTypedAnswer {
    public static func decode(_ payload: [UInt8]) -> ModsAnswer<Self>? {
        guard let envelope = try? JSONDecoder().decode(
            ModsTypedEnvelope<Self>.self,
            from: Data(payload),
        ) else { return nil }

        return ModsAnswer(status: envelope.status, diagnostic: envelope.message, value: envelope.value)
    }
}

extension ModsTransport {
    func request<Answer: ModsTypedAnswer>(
        _ request: ModsRequest,
        as _: Answer.Type,
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsAnswer<Answer> {
        let response = try await self.request(request, deadline: deadline)
        let value = response.value.flatMap { tree in
            try? JSONDecoder().decode(Answer.self, from: Data(ModsCodec.emit(tree)))
        }
        return ModsAnswer(status: response.status, diagnostic: response.diagnostic, value: value)
    }
}

public enum ModsTransportChoice: String, Sendable, CaseIterable {
    case service = "service"
    case helper = "helper"

    var hostOrder: [ModsHostKind] {
        switch self {
        case .service:
            [.service, .helper]

        case .helper:
            [.helper, .service]
        }
    }
}

@MemberwiseInit(access: "internal")
struct ModsLink: Sendable {
    let open: @Sendable () async throws(ModsSessionError) -> ModsChannel

    init(wire: some ModsWire) {
        self.init { () async throws(ModsSessionError) -> ModsChannel in
            try await wire.openChannel()
        }
    }

    static func chain(_ candidates: [@Sendable () -> Self]) -> Self {
        Self { () async throws(ModsSessionError) -> ModsChannel in
            guard let last = candidates.last else { throw .notRunning }

            for candidate in candidates.dropLast() {
                do {
                    return try await candidate().open()
                } catch {
                    Log.shared.emit(
                        "mods.transport.demoted",
                        category: .mods,
                        level: .warning,
                        message: String(describing: error),
                    )
                }
            }
            return try await last().open()
        }
    }
}

enum ModsLinkEvent: Sendable {
    case frame(ModsFrameKind, [UInt8])
    case failed(ModsSessionError)
}

@MemberwiseInit
struct ModsChannel: Sendable {
    let events: AsyncStream<ModsLinkEvent>
    let send: @Sendable (ModsFrameKind, [UInt8]) async -> Bool
    let close: @Sendable () async -> Void
    let abort: @Sendable () async -> Void
    var settle: @Sendable () async -> Void = {}
}

final class ModsOutbox: Sendable {
    private struct State: Sendable {
        var continuation: AsyncStream<ModsLinkEvent>.Continuation?
        var began = false
    }

    private let state = Locked(State())

    func begin() -> AsyncStream<ModsLinkEvent>? {
        state.withLock { state in
            guard !state.began else { return nil }

            state.began = true
            let (stream, continuation) = AsyncStream.makeStream(of: ModsLinkEvent.self)
            state.continuation = continuation
            return stream
        }
    }

    func frame(_ kind: ModsFrameKind, _ payload: [UInt8]) {
        state.withLock { $0.continuation }?.yield(.frame(kind, payload))
    }

    func fail(_ error: ModsSessionError) {
        guard let continuation = take() else { return }

        continuation.yield(.failed(error))
        continuation.finish()
    }

    func finish() {
        take()?.finish()
    }

    private func take() -> AsyncStream<ModsLinkEvent>.Continuation? {
        state.withLock { state in
            defer { state.continuation = nil }
            return state.continuation
        }
    }
}

protocol ModsWire: Sendable {
    var outbox: ModsOutbox { get }

    func connect() async throws(ModsSessionError)
    func transmit(_ kind: ModsFrameKind, _ payload: [UInt8]) async -> Bool
    func close() async
    func abort() async
    func settle() async
}

extension ModsWire {
    func settle() {}

    func openChannel() async throws(ModsSessionError) -> ModsChannel {
        guard let events = outbox.begin() else { throw .notRunning }

        do {
            try await connect()
        } catch {
            outbox.finish()
            throw error
        }

        return ModsChannel(
            events: events,
            send: { [self] kind, payload in await transmit(kind, payload) },
            close: { [self] in await close() },
            abort: { [self] in await abort() },
            settle: { [self] in await settle() },
        )
    }
}

final class ModsReplyBox<Value: Sendable>: Sendable {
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

    func resolve(_ result: Result<Value, ModsSessionError>) {
        let continuation = state.withLock {
            state -> CheckedContinuation<Result<Value, ModsSessionError>, Never>? in
            guard state.terminal == nil else { return nil }

            state.terminal = result
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(returning: result)
    }
}

enum ModsOpen {
    static func reply<Value: Sendable>(
        timeout: Duration,
        _ register: (@escaping @Sendable (Value) -> Void) -> Void,
    ) async throws(ModsSessionError) -> Value {
        let gate = ModsReplyBox<Value>()
        let timer = OwnedTask.run(priority: .utility) {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            gate.resolve(.failure(.timeout))
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
                register { value in
                    timer.cancel()
                    gate.resolve(.success(value))
                }
            }
        } onCancel: {
            timer.cancel()
            gate.resolve(.failure(.cancelled))
        }

        return try result.get()
    }
}

enum ModsHostKind: Sendable {
    case service
    case helper
}

public func modsTransportFactory(
    choice: @escaping @MainActor () -> ModsTransportChoice,
) -> @MainActor (URL) -> any ModsTransport {
    { helperURL in
        let candidates: [@Sendable () -> ModsLink] = choice().hostOrder.map { kind in
            { hostLink(kind, helperURL: helperURL) }
        }
        return ModsSession(link: ModsLink.chain(candidates))
    }
}

private func hostLink(_ kind: ModsHostKind, helperURL: URL) -> ModsLink {
    switch kind {
    case .service:
        ModsLink(wire: ModsServiceLink(openTimeout: .seconds(5)))

    case .helper:
        ModsLink(wire: ModsProcessLink(executable: helperURL))
    }
}

extension ModsSession {
    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
    ) {
        self.init(link: ModsLink(wire: ModsProcessLink(
            executable: executable,
            arguments: arguments,
            environment: environment,
        )))
    }

    public init(
        serviceName: String = ModsServiceIdentity.serviceIdentifier(),
        openTimeout: Duration = .seconds(15),
    ) {
        self.init(link: ModsLink(wire: ModsServiceLink(
            serviceName: serviceName,
            openTimeout: openTimeout,
            mechanism: .connection,
        )))
    }
}
