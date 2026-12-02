import Foundation
import ModsABI
import ModsHelperRuntime
import XPC

@main
enum Entry {
    static func main() {
        let listener = NSXPCListener.service()
        let delegate = ModsServiceListener()
        listener.delegate = delegate
        listener.resume()

        let session = sessionListener()
        withExtendedLifetime((listener, delegate, session)) {
            dispatchMain()
        }
    }

    private static func sessionListener() -> XPCListener? {
        guard #available(macOS 26.0, *) else { return nil }

        let service = ModsServiceIdentity.serviceIdentifier()
        let application = ModsServiceIdentity.applicationIdentifier()
        guard let requirement = ModsPeer.sessionRequirement(identifier: application) else {
            NSLog("Mods service session requirement unavailable; the connection path serves.")
            return nil
        }

        do {
            return try XPCListener(service: service, requirement: requirement) { request in
                ModsXPCSessionListener.accept(request)
            }
        } catch {
            NSLog("Mods service session listener unavailable: %@", String(describing: error))
            return nil
        }
    }
}

final class ModsServiceListener: NSObject, NSXPCListenerDelegate {
    func listener(
        _: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection,
    ) -> Bool {
        if let refusal = ModsPosture.refusal() {
            NSLog("Mods service posture refused: %@", refusal.rawValue)
            newConnection.invalidate()
            return false
        }
        if let refusal = ModsPeer.refusal(
            peerPID: newConnection.processIdentifier,
            expectedIdentifier: ModsServiceIdentity.applicationIdentifier(),
        ) {
            NSLog("Mods service peer refused: %@", refusal.rawValue)
            newConnection.invalidate()
            return false
        }

        let session = ModsServiceSession(connection: newConnection)
        newConnection.invalidationHandler = { [weak session] in
            session?.invalidate()
        }
        newConnection.exportedInterface = NSXPCInterface(with: (any ModsServiceXPC).self)
        newConnection.remoteObjectInterface = NSXPCInterface(with: (any ModsClientXPC).self)
        newConnection.exportedObject = session
        newConnection.resume()
        return true
    }
}

final class ModsServiceSession: NSObject, ModsServiceXPC {
    private var connection: NSXPCConnection?
    private let link = ModsServiceLink()

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func open(reply: (Bool, String) -> Void) {
        guard let connection,
              let client = connection.remoteObjectProxy as? (any ModsClientXPC) else {
            reply(false, "The client did not export a receiver.")
            return
        }

        link.attach { event in
            switch event {
            case let .frame(kind, payload):
                client.receive(kind.rawValue, Data(payload))

            case let .died(reason):
                client.died(reason)
            }
            return true
        }
        switch link.open(hostVersion: ModsHostVersion.host) {
        case .alreadyOpen, .opened:
            reply(true, "")

        case let .refused(reason):
            reply(false, reason)
        }
    }

    func send(_ kind: UInt8, _ payload: Data) {
        guard let frameKind = ModsFrameKind(rawValue: kind) else {
            link.fail("An unknown frame kind arrived.")
            return
        }

        link.write(frameKind, [UInt8](payload))
    }

    func close() {
        link.end()
    }

    func invalidate() {
        close()
        connection = nil
    }
}

@available(macOS 26.0, *)
final class ModsXPCSessionPeer: Sendable {
    private let link = ModsServiceLink()

    func attach(_ session: XPCSession) {
        link.attach { [weak session] event in
            guard let session else { return false }

            do {
                try session.send(Self.message(for: event))
                return true
            } catch {
                return false
            }
        }
    }

    func handle(_ message: ModsXPCMessage) -> any Encodable? {
        switch message {
        case .open:
            switch link.open(hostVersion: ModsHostVersion.host) {
            case .alreadyOpen, .opened:
                return ModsXPCMessage.opened(ok: true, reason: "")

            case let .refused(reason):
                return ModsXPCMessage.opened(ok: false, reason: reason)
            }

        case let .frame(kind, payload):
            link.write(kind, [UInt8](payload))
            return nil

        case .close:
            link.end()
            return nil

        case .died, .opened:
            link.notify("An unexpected session message arrived.")
            return nil
        }
    }

    func end() {
        link.end()
    }

    private static func message(for event: ModsServiceEngine.Event) -> ModsXPCMessage {
        switch event {
        case let .frame(kind, payload):
            .frame(kind: kind, payload: Data(payload))

        case let .died(reason):
            .died(reason: reason)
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
            incomingMessageHandler: { (message: ModsXPCMessage) -> any Encodable? in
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
