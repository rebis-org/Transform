public import Foundation
public import ModsABI
import Macros
import Substrate

actor ModsConnectionLink: ModsLink {
    private let serviceName: String
    private let openTimeout: Duration
    private var connection: NSXPCConnection?
    private var proxy: any ModsServiceXPC?
    private var continuation: AsyncStream<ModsLinkEvent>.Continuation?
    private var opened = false
    private var closing = false

    init(
        serviceName: String = ModsServiceIdentity.serviceIdentifier(),
        openTimeout: Duration = .seconds(15),
    ) {
        self.serviceName = serviceName
        self.openTimeout = openTimeout
    }

    func open() async throws(ModsSessionError) -> ModsChannel {
        guard !opened else { throw ModsSessionError.notRunning }

        let (stream, continuation) = AsyncStream.makeStream(of: ModsLinkEvent.self)
        self.continuation = continuation

        let connection = NSXPCConnection(serviceName: serviceName)
        let receiver = ModsConnectionReceiver(
            onFrame: { kind, payload in
                continuation.yield(.frame(kind, payload))
            },
            onDeath: { reason in
                continuation.yield(.failed(.protocolViolation(reason)))
                continuation.finish()
            },
        )
        connection.exportedInterface = NSXPCInterface(with: (any ModsClientXPC).self)
        connection.exportedObject = receiver
        connection.remoteObjectInterface = NSXPCInterface(with: (any ModsServiceXPC).self)
        connection.interruptionHandler = { [weak self] in
            FireAndForget.run { await self?.fail(.notRunning) }
        }
        connection.invalidationHandler = { [weak self] in
            FireAndForget.run { await self?.fail(.notRunning) }
        }
        self.connection = connection
        connection.resume()

        guard let remote = connection.remoteObjectProxyWithErrorHandler({ [weak self] error in
            FireAndForget.run { await self?.fail(.protocolViolation(String(describing: error))) }
        }) as? (any ModsServiceXPC) else {
            connection.invalidate()
            self.connection = nil
            continuation.finish()
            throw ModsSessionError.launchFailed("The mods service is not installed.")
        }

        do {
            let opened = try await ModsOpen.reply(timeout: openTimeout) { reply in
                remote.open { ok, reason in
                    reply((ok, reason))
                }
            }
            guard opened.0 else {
                throw ModsSessionError.launchFailed(
                    opened.1.isEmpty ? "The mods service did not open." : opened.1,
                )
            }
        } catch {
            connection.invalidate()
            self.connection = nil
            proxy = nil
            self.continuation = nil
            continuation.finish()
            throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
        }

        proxy = remote
        opened = true
        return ModsChannel(
            events: stream,
            send: { [weak self] kind, payload in
                await self?.send(kind, payload: payload) ?? false
            },
            close: { [weak self] in await self?.close() },
            abort: { [weak self] in await self?.abort() },
        )
    }

    func send(_ kind: ModsFrameKind, payload: [UInt8]) -> Bool {
        guard let proxy else { return false }

        proxy.send(kind.rawValue, Data(payload))
        return true
    }

    func abort() {
        connection?.invalidate()
        connection = nil
        proxy = nil
        finish()
    }

    func close() {
        guard !closing else { return }

        closing = true
        connection?.invalidate()
        connection = nil
        proxy = nil
        finish()
    }

    private func fail(_ error: ModsSessionError) {
        guard let continuation else { return }

        self.continuation = nil
        continuation.yield(.failed(error))
        continuation.finish()
    }

    private func finish() {
        continuation?.finish()
        continuation = nil
    }
}

@MemberwiseInit(access: "internal")
public final class ModsConnectionReceiver: NSObject, ModsClientXPC, Sendable {
    private let onFrame: @Sendable (ModsFrameKind, [UInt8]) -> Void
    private let onDeath: @Sendable (String) -> Void

    public func receive(_ kind: UInt8, _ payload: Data) {
        guard let frameKind = ModsFrameKind(rawValue: kind) else {
            onDeath("An unknown frame kind arrived.")
            return
        }

        onFrame(frameKind, [UInt8](payload))
    }

    public func died(_ reason: String) {
        onDeath(reason)
    }
}
