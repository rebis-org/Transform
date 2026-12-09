import Darwin
import Foundation
import ModsABI
import Substrate

actor ModsProcessLink: ModsLink {
    private static let stderrBytes = 2_048

    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]?
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let error = Pipe()
    private let tasks = TaskRegistry<String>()

    private var continuation: AsyncStream<ModsLinkEvent>.Continuation?
    private var opened = false
    private var closing = false
    private var launchedPID: Int32 = 0
    private var exitStatus: Int32?
    private var exitSignalled = false
    private var stderrRing = [UInt8](repeating: 0, count: ModsProcessLink.stderrBytes)
    private var stderrCount = 0
    private var stderrWrite = 0
    private var stderrEnded = false
    private var stderrReported = false

    init(executable: URL, arguments: [String] = [], environment: [String: String]? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    func open() throws(ModsSessionError) -> ModsChannel {
        ModsSignals.ignorePeerClosure()
        guard !opened else { throw ModsSessionError.notRunning }
        guard FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)) else {
            throw ModsSessionError.executableMissing
        }

        opened = true
        let (stream, continuation) = AsyncStream.makeStream(of: ModsLinkEvent.self)
        self.continuation = continuation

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
            opened = false
            self.continuation = nil
            continuation.finish()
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
                    await self?.emit(.frame(kind, payload))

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

        return ModsChannel(
            events: stream,
            send: { [weak self] kind, payload in
                await self?.send(kind, payload: payload) ?? false
            },
            close: { [weak self] in await self?.close() },
            abort: { [weak self] in await self?.abort() },
            settle: { [weak self] in await self?.settle() },
        )
    }

    func send(_ kind: ModsFrameKind, payload: [UInt8]) -> Bool {
        ModsFrame.write(kind: kind, payload: payload, to: input.fileHandleForWriting) == nil
    }

    func abort() {
        guard process.isRunning else { return }

        process.terminate()
        scheduleSIGKILL()
    }

    func close() async {
        guard !closing else { return }

        closing = true
        finish()
        if process.isRunning {
            process.terminate()
        }
        scheduleSIGKILL()
        try? input.fileHandleForWriting.close()
        tasks.cancel("read")
        tasks.cancel("stderr")
        await settle()
    }

    func settle() async {
        await tasks.worker("stderr")?.value
        await tasks.worker("exit")?.value
    }

    private func emit(_ event: ModsLinkEvent) {
        continuation?.yield(event)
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
        let capacity = stderrRing.count
        for byte in chunk {
            stderrRing[stderrWrite] = byte
            stderrWrite = (stderrWrite + 1) % capacity
            if stderrCount < capacity {
                stderrCount += 1
            }
        }
    }

    private func finishStderr() {
        stderrEnded = true
        reportTermination()
    }

    private func reportTermination() {
        guard !closing, !stderrReported, let status = exitStatus, stderrEnded else { return }

        stderrReported = true
        let tail = stderrTail()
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

    private func stderrTail() -> String {
        let capacity = stderrRing.count
        let count = stderrCount
        guard count > 0 else { return "" }

        let start = (stderrWrite - count + capacity) % capacity
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for offset in 0 ..< count {
            bytes.append(stderrRing[(start + offset) % capacity])
        }
        return String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
