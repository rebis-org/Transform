import Darwin
import Foundation
import LightweightCodeRequirements
import ModsABI
import Substrate
import XPC

actor ModsProcessLink: ModsWire {
    private static let stderrBytes = 2_048

    nonisolated let outbox = ModsOutbox()

    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]?
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let error = Pipe()
    private let tasks = TaskRegistry<String>()

    private var closing = false
    private var launchedPID: Int32 = 0
    private var exitStatus: Int32?
    private var exitSignalled = false
    private var stderrTail = Data()
    private var stderrEnded = false
    private var stderrReported = false

    init(executable: URL, arguments: [String] = [], environment: [String: String]? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    func connect() throws(ModsSessionError) {
        ModsSignals.ignorePeerClosure()
        guard FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)) else {
            throw ModsSessionError.executableMissing
        }

        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        process.terminationHandler = { [weak self] terminated in
            let status = terminated.terminationStatus
            let signalled = terminated.terminationReason == .uncaughtSignal
            guard let self else { return }

            FireAndForget.run { await self.exited(status: status, signalled: signalled) }
        }

        do {
            try process.run()
        } catch {
            let message = String(describing: error)
            Log.shared.emit(
                "mods.helper.launchFailed",
                category: .mods,
                level: .error,
                message: message,
                fields: ["executable": .text(executable.lastPathComponent)],
                error: error,
            )
            throw ModsSessionError.launchFailed(message)
        }

        launchedPID = process.processIdentifier
        let outputHandle = output.fileHandleForReading
        let errorHandle = error.fileHandleForReading

        tasks.spawn("read") { [weak self] in
            while !Task.isCancelled {
                switch ModsFrame.read(from: outputHandle) {
                case let .frame(kind, payload):
                    await self?.emit(kind, payload)

                case .end:
                    return

                case let .refused(status, message):
                    await self?.fail(.protocolViolation("\(status.rawValue): \(message)"))
                    return
                }
            }
        }

        tasks.spawn("stderr") { [weak self] in
            while !Task.isCancelled {
                guard let chunk = try? errorHandle.read(upToCount: 4_096), !chunk.isEmpty else { break }

                await self?.appendStderr(chunk)
            }
            await self?.finishStderr()
        }
    }

    func transmit(_ kind: ModsFrameKind, _ payload: [UInt8]) -> Bool {
        ModsFrame.write(kind: kind, payload: payload, to: input.fileHandleForWriting) == nil
    }

    func abort() {
        stop()
    }

    func close() async {
        guard !closing else { return }

        closing = true
        outbox.finish()
        stop()
        try? input.fileHandleForWriting.close()
        tasks.cancel("read")
        tasks.cancel("stderr")
        await settle()
    }

    func settle() async {
        await tasks.worker("stderr")?.value
        await tasks.worker("exit")?.value
    }

    private func emit(_ kind: ModsFrameKind, _ payload: [UInt8]) {
        outbox.frame(kind, payload)
    }

    private func fail(_ error: ModsSessionError) {
        outbox.fail(error)
    }

    private func exited(status: Int32, signalled: Bool) {
        guard exitStatus == nil else { return }

        exitStatus = status
        exitSignalled = signalled
        if !closing {
            fail(.ended(status: status, signalled: signalled))
        }
        tasks.spawn("exit") { [weak self] in
            guard let self else { return }

            await tasks.worker("stderr")?.value
            await reportTermination()
        }
    }

    private func stop() {
        guard process.isRunning else { return }

        process.terminate()
        scheduleSIGKILL()
    }

    private func scheduleSIGKILL() {
        let pid = launchedPID
        tasks.spawn("kill") { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            await self?.killIfUnchanged(pid: pid)
        }
    }

    private func killIfUnchanged(pid: Int32) {
        guard pid > 0, process.isRunning, process.processIdentifier == pid else { return }

        kill(pid, SIGKILL)
    }

    private func appendStderr(_ chunk: Data) {
        stderrTail.append(chunk)
        if stderrTail.count > Self.stderrBytes {
            stderrTail.removeFirst(stderrTail.count - Self.stderrBytes)
        }
    }

    private func finishStderr() {
        stderrEnded = true
        reportTermination()
    }

    private func reportTermination() {
        guard !closing, !stderrReported, let status = exitStatus, stderrEnded else { return }

        stderrReported = true
        let tail = stderrText
        Log.shared.emit(
            "mods.helper.ended",
            category: .mods,
            level: .error,
            message: tail.isEmpty ? "The Mods helper ended without a diagnostic." : tail,
            fields: [
                "status": .integer(Int64(status)),
                "termination": .text(exitSignalled ? "signal" : "exit"),
            ],
        )
    }

    private var stderrText: String {
        String(decodingUTF8: stderrTail)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

actor ModsServiceLink: ModsWire {
    enum Mechanism: Sendable {
        case preferred

        case connection
    }

    nonisolated let outbox = ModsOutbox()

    private let serviceName: String
    private let openTimeout: Duration
    private let mechanism: Mechanism
    private var connection: NSXPCConnection?
    private var proxy: any ModsServiceXPC?
    private var modern: AnyObject?
    private var closing = false

    init(
        serviceName: String = ModsServiceIdentity.serviceIdentifier(),
        openTimeout: Duration = .seconds(15),
        mechanism: Mechanism = .preferred,
    ) {
        self.serviceName = serviceName
        self.openTimeout = openTimeout
        self.mechanism = mechanism
    }

    func connect() async throws(ModsSessionError) {
        switch mechanism {
        case .connection:
            try await connectConnection()

        case .preferred:
            if #available(macOS 26.0, *) {
                try await connectSession()
            } else {
                try await connectConnection()
            }
        }
    }

    func transmit(_ kind: ModsFrameKind, _ payload: [UInt8]) -> Bool {
        if #available(macOS 26.0, *), let session = modern as? XPCSession {
            do {
                try session.send(ModsXPCMessage.frame(kind: kind, payload: Data(payload)))
                return true
            } catch {
                fail(.notRunning)
                return false
            }
        }

        guard let proxy else { return false }

        proxy.send(kind.rawValue, Data(payload))
        return true
    }

    func close() {
        guard !closing else { return }

        closing = true
        if #available(macOS 26.0, *), let session = modern as? XPCSession {
            modern = nil
            try? session.send(ModsXPCMessage.close)
            session.cancel(reason: "shutdown")
        } else {
            discardConnection()
        }
        outbox.finish()
    }

    func abort() {
        if #available(macOS 26.0, *), let session = modern as? XPCSession {
            modern = nil
            session.cancel(reason: "deadline")
        } else {
            discardConnection()
        }
        outbox.finish()
    }

    private func discardConnection() {
        connection?.invalidate()
        connection = nil
        proxy = nil
    }

    private func fail(_ error: ModsSessionError) {
        outbox.fail(error)
    }

    private func connectConnection() async throws(ModsSessionError) {
        let outbox = outbox
        let connection = NSXPCConnection(serviceName: serviceName)
        let receiver = ModsConnectionReceiver(
            onFrame: { kind, payload in outbox.frame(kind, payload) },
            onDeath: { reason in outbox.fail(.protocolViolation(reason)) },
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
            throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
        }

        proxy = remote
    }

    @available(macOS 26.0, *)
    private func connectSession() async throws(ModsSessionError) {
        let outbox = outbox
        let received: @Sendable (ModsXPCMessage) -> any Encodable? = { message in
            switch message {
            case let .frame(kind, payload):
                outbox.frame(kind, [UInt8](payload))

            case let .died(reason):
                outbox.fail(.protocolViolation(reason))

            case .close:
                outbox.fail(.notRunning)

            case .open, .opened:
                break
            }
            return nil
        }
        let cancelled: @Sendable (XPCRichError) -> Void = { _ in
            outbox.fail(.notRunning)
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
            throw ModsSessionError.launchFailed(String(describing: error))
        }

        guard let requirement = Self.peerRequirement(ModsServiceIdentity.serviceIdentifier()) else {
            session.cancel(reason: "peer requirement unavailable")
            throw ModsSessionError.launchFailed("The mods service peer requirement is unavailable.")
        }

        session.setPeerRequirement(requirement)
        modern = session

        do {
            try session.activate()
        } catch {
            session.cancel(reason: "open failed")
            modern = nil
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
            modern = nil
            throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
        }
    }

    @available(macOS 26.0, *)
    private static func peerRequirement(_ identifier: String) -> XPCPeerRequirement? {
        guard let requirement = try? ProcessCodeRequirement.allOf(requirement: {
            TeamIdentifierMatchesCurrentProcess()
            SigningIdentifier(identifier)
            ProcessCodeSigningFlags.isSuperset(of: [.isHardenedRuntimeEnforced])
        }) else { return nil }

        return .codeRequirement(requirement)
    }
}

private final class ModsConnectionReceiver: NSObject, ModsClientXPC, Sendable {
    private let onFrame: @Sendable (ModsFrameKind, [UInt8]) -> Void
    private let onDeath: @Sendable (String) -> Void

    init(
        onFrame: @escaping @Sendable (ModsFrameKind, [UInt8]) -> Void,
        onDeath: @escaping @Sendable (String) -> Void,
    ) {
        self.onFrame = onFrame
        self.onDeath = onDeath
        super.init()
    }

    func receive(_ kind: UInt8, _ payload: Data) {
        guard let frameKind = ModsFrameKind(rawValue: kind) else {
            onDeath("An unknown frame kind arrived.")
            return
        }

        onFrame(frameKind, [UInt8](payload))
    }

    func died(_ reason: String) {
        onDeath(reason)
    }
}
