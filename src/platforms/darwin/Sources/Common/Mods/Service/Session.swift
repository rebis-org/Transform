import Foundation
import ModsABI
import ModsHelperRuntime
import Synchronization
import XPC

final class ModsXPCSessionPeer: Sendable {
    private typealias Sender = @Sendable (ModsXPCMessage) -> Bool

    private let engine = ModsServiceEngine()
    private let sender = Mutex<Sender?>(nil)

    func attach(_ session: XPCSession) {
        sender.withLock { state in
            state = { [weak session] message in
                guard let session else { return false }

                do {
                    try session.send(message)
                    return true
                } catch {
                    return false
                }
            }
        }
    }

    func handle(_ message: ModsXPCMessage) -> (any Encodable)? {
        switch message {
        case .open:
            let admission = engine.open(hostVersion: ModsHostVersion.host) { [weak self] event in
                self?.push(event)
            }
            switch admission {
            case .alreadyOpen, .opened:
                return ModsXPCMessage.opened(ok: true, reason: "")

            case let .refused(reason):
                return ModsXPCMessage.opened(ok: false, reason: reason)
            }

        case let .frame(kind, payload):
            if let refusal = engine.write(kind, [UInt8](payload)) {
                push(.died(refusal))
            }
            return nil

        case .close:
            engine.end()
            return nil

        case .died, .opened:
            push(.died("An unexpected session message arrived."))
            return nil
        }
    }

    func end() {
        engine.end()
        sender.withLock { $0 = nil }
    }

    private func push(_ event: ModsServiceEngine.Event) {
        let message: ModsXPCMessage = switch event {
        case let .frame(kind, payload):
            .frame(kind: kind, payload: Data(payload))

        case let .died(reason):
            .died(reason: reason)
        }
        guard let send = sender.withLock({ $0 }) else { return }
        guard send(message) else {
            end()
            return
        }
    }
}

@available(macOS 26.0, *)
enum ModsXPCSessionListener {
    static func accept(
        _ request: XPCListener.IncomingSessionRequest,
    ) -> XPCListener.IncomingSessionRequest.Decision {
        if let refusal = ModsPosture.refusal() {
            return request.reject(reason: refusal.rawValue)
        }

        let peer = ModsXPCSessionPeer()
        let (decision, session) = request.accept(
            incomingMessageHandler: { (message: ModsXPCMessage) -> (any Encodable)? in
                peer.handle(message)
            },
            cancellationHandler: { _ in
                peer.end()
            },
        )
        peer.attach(session)
        return decision
    }
}
