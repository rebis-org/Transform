import Foundation
import ModsABI
import ModsHelperRuntime
import Synchronization

final class ModsServiceEngine: Sendable {
    enum Event: Sendable {
        case frame(ModsFrameKind, [UInt8])
        case died(String)
    }

    enum Admission: Sendable {
        case opened
        case alreadyOpen
        case refused(String)
    }

    private enum Phase: Equatable, Sendable {
        case idle
        case serving
        case ended
    }

    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private let phase = Mutex(Phase.idle)

    func open(hostVersion: String, sink: @escaping @Sendable (Event) -> Void) -> Admission {
        if let refusal = ModsPosture.refusal() {
            return .refused(refusal.rawValue)
        }

        let admission = phase.withLock { phase -> Admission in
            switch phase {
            case .idle:
                phase = .serving
                return .opened

            case .serving:
                return .alreadyOpen

            case .ended:
                return .refused("The session is closed.")
            }
        }
        guard case .opened = admission else { return admission }

        let input = inputPipe.fileHandleForReading
        let engineOutput = outputPipe.fileHandleForWriting
        let helper = Thread {
            defer {
                try? input.close()
                try? engineOutput.close()
            }
            ModsHelperServer(input: input, output: engineOutput, hostVersion: hostVersion).run()
        }
        helper.name = "mods.service.engine"
        helper.start()

        let output = outputPipe.fileHandleForReading
        let pump = Thread {
            defer { try? output.close() }
            while true {
                switch ModsFrame.read(from: output) {
                case let .frame(kind, payload):
                    guard self.phase.withLock({ $0 == .serving }) else { return }

                    sink(.frame(kind, payload))

                case .end:
                    self.end()
                    return

                case let .refused(status, message):
                    guard self.phase.withLock({ $0 == .serving }) else { return }

                    sink(.died("\(status.rawValue): \(message)"))
                    self.end()
                    return
                }
            }
        }
        pump.name = "mods.service.pump"
        pump.start()
        return .opened
    }

    func write(_ kind: ModsFrameKind, _ payload: [UInt8]) -> String? {
        let current = phase.withLock { $0 }
        switch current {
        case .idle:
            end()
            return "The session is not open."

        case .ended:
            return "The session is closed."

        case .serving:
            break
        }

        guard let frame = ModsFrame.frame(kind: kind, payload: payload) else {
            end()
            return "A frame payload exceeds the bound."
        }

        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: Data(frame))
            return nil
        } catch {
            end()
            return "The engine input closed."
        }
    }

    func end() {
        let shouldClose = phase.withLock { phase -> Bool in
            guard phase != .ended else { return false }

            phase = .ended
            return true
        }
        guard shouldClose else { return }

        try? inputPipe.fileHandleForWriting.close()
    }
}

final class ModsServiceLink: Sendable {
    typealias Sink = @Sendable (ModsServiceEngine.Event) -> Bool

    private let engine = ModsServiceEngine()
    private let sink = Mutex<Sink?>(nil)

    func attach(_ sink: @escaping Sink) {
        self.sink.withLock { $0 = sink }
    }

    func detach() {
        sink.withLock { $0 = nil }
    }

    func open(hostVersion: String) -> ModsServiceEngine.Admission {
        let admission = engine.open(hostVersion: hostVersion) { [weak self] event in
            self?.push(event)
        }
        guard case .refused = admission else { return admission }

        detach()
        return admission
    }

    func write(_ kind: ModsFrameKind, _ payload: [UInt8]) {
        guard let refusal = engine.write(kind, payload) else { return }

        push(.died(refusal))
    }

    func notify(_ reason: String) {
        push(.died(reason))
    }

    func fail(_ reason: String) {
        notify(reason)
        end()
    }

    func end() {
        engine.end()
        detach()
    }

    private func push(_ event: ModsServiceEngine.Event) {
        guard let send = sink.withLock({ $0 }) else { return }
        guard send(event) else {
            end()
            return
        }
    }
}
