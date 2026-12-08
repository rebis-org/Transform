import Foundation
import ModsABI
import ModsHelperRuntime

final class ModsServiceSession: NSObject, ModsServiceXPC {
    private var connection: NSXPCConnection?
    private let engine = ModsServiceEngine()
    private var client: any ModsClientXPC?

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func open(reply: (Bool, String) -> Void) {
        guard let connection,
              let client = connection.remoteObjectProxy as? (any ModsClientXPC) else {
            reply(false, "The client did not export a receiver.")
            return
        }

        let admission = engine.open(hostVersion: ModsHostVersion.host) { event in
            switch event {
            case let .frame(kind, payload):
                client.receive(kind.rawValue, Data(payload))

            case let .died(reason):
                client.died(reason)
            }
        }
        switch admission {
        case .opened:
            self.client = client
            reply(true, "")

        case .alreadyOpen:
            reply(true, "")

        case let .refused(reason):
            reply(false, reason)
        }
    }

    func send(_ kind: UInt8, _ payload: Data) {
        guard let frameKind = ModsFrameKind(rawValue: kind) else {
            client?.died("An unknown frame kind arrived.")
            engine.end()
            return
        }

        if let refusal = engine.write(frameKind, [UInt8](payload)) {
            client?.died(refusal)
        }
    }

    func close() {
        engine.end()
        client = nil
    }

    func invalidate() {
        close()
        connection = nil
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
