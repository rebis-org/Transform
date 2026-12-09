import Foundation
import LightweightCodeRequirements
import ModsABI
import XPC

@available(macOS 26.0, *)
actor ModsXPCLink: ModsLink {
    private let serviceName: String
    private let openTimeout: Duration
    private var session: XPCSession?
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

        let received: @Sendable (ModsXPCMessage) -> (any Encodable)? = { message in
            switch message {
            case let .frame(kind, payload):
                continuation.yield(.frame(kind, [UInt8](payload)))

            case let .died(reason):
                continuation.yield(.failed(.protocolViolation(reason)))
                continuation.finish()

            case .close:
                continuation.yield(.failed(.notRunning))
                continuation.finish()

            case .open, .opened:
                break
            }
            return nil
        }
        let cancelled: @Sendable (XPCRichError) -> Void = { _ in
            continuation.yield(.failed(.notRunning))
            continuation.finish()
        }

        let session: XPCSession
        do {
            session = try XPCSession(
                xpcService: serviceName,
                options: [.inactive],
                incomingMessageHandler: received,
                cancellationHandler: cancelled,
            )
        } catch {
            self.continuation = nil
            continuation.finish()
            throw ModsSessionError.launchFailed(String(describing: error))
        }

        guard let requirement = Self.peerRequirement(ModsServiceIdentity.serviceIdentifier()) else {
            session.cancel(reason: "peer requirement unavailable")
            self.continuation = nil
            continuation.finish()
            throw ModsSessionError.launchFailed("The mods service peer requirement is unavailable.")
        }

        session.setPeerRequirement(requirement)
        self.session = session

        do {
            try session.activate()
        } catch {
            session.cancel(reason: "open failed")
            self.session = nil
            self.continuation = nil
            continuation.finish()
            throw ModsSessionError.launchFailed(String(describing: error))
        }

        do {
            let reply = try await ModsOpen.reply(timeout: openTimeout) { completion in
                do {
                    try session.send(ModsXPCMessage.open) { (result: Result<ModsXPCMessage, any Error>) in
                        switch result {
                        case let .success(message):
                            completion(message)

                        case let .failure(error):
                            completion(.died(reason: String(describing: error)))
                        }
                    }
                } catch {
                    completion(.died(reason: String(describing: error)))
                }
            }
            guard case let .opened(ok, reason) = reply else {
                throw ModsSessionError.launchFailed("The mods service did not open.")
            }
            guard ok else {
                throw ModsSessionError.launchFailed(reason.isEmpty ? "The mods service did not open." : reason)
            }
        } catch {
            session.cancel(reason: "open failed")
            self.session = nil
            self.continuation = nil
            continuation.finish()
            throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
        }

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
        guard let session else { return false }

        do {
            try session.send(ModsXPCMessage.frame(kind: kind, payload: Data(payload)))
            return true
        } catch {
            fail(.notRunning)
            return false
        }
    }

    func abort() {
        session?.cancel(reason: "deadline")
        session = nil
        finish()
    }

    func close() {
        guard !closing else { return }

        closing = true
        if let session {
            try? session.send(ModsXPCMessage.close)
            session.cancel(reason: "shutdown")
        }
        session = nil
        finish()
    }

    private static func peerRequirement(_ identifier: String) -> XPCPeerRequirement? {
        guard let requirement = try? ProcessCodeRequirement.allOf(requirement: {
            TeamIdentifierMatchesCurrentProcess()
            SigningIdentifier(identifier)
            ProcessCodeSigningFlags.isSuperset(of: [.isHardenedRuntimeEnforced])
        }) else { return nil }

        return .codeRequirement(requirement)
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
