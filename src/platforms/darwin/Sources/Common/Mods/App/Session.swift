public import Foundation
public import ModsABI
import Observation
import Substrate

public enum ModsPaths {
    public static var defaultRoot: URL { ModsRoot.defaultRoot }

    public static func bundledHelper(in bundle: Bundle = .main) -> URL? {
        ModsRoot.helper(in: bundle)
    }

    public static func bookmark(for root: URL) -> Data? {
        try? root.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

@MainActor
@Observable
public final class ModsScope {
    public private(set) var root: URL = ModsPaths.defaultRoot
    public private(set) var usesDefaultRoot = true
    private var access: ScopedAccess?

    public func resolve(_ bookmark: Data?) {
        access = nil
        if let bookmark, let url = Self.open(bookmark) {
            access = ScopedAccess(url)
            root = url
            usesDefaultRoot = false
        } else {
            root = ModsPaths.defaultRoot
            usesDefaultRoot = true
        }
    }

    private static func open(_ data: Data) -> URL? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &stale,
        ) else { return nil }

        return url
    }
}

private final class ScopedAccess {
    private let url: URL

    init(_ url: URL) {
        self.url = url
        _ = url.startAccessingSecurityScopedResource()
    }

    deinit {
        url.stopAccessingSecurityScopedResource()
    }
}

enum ModsHandshake {
    static var request: ModsRequest {
        ModsRequest(
            capability: ModsControl.capability,
            method: ModsControl.hello.rawValue,
            id: 0,
            payload: ModsHello(
                abi: ModsABI.version,
                hostVersion: ModsHostVersion.host,
                capabilities: ModsABI.active.map { id in
                    let descriptor = ModsABI.capability(id)
                    return ModsCapabilityRef(capability: descriptor.name, version: descriptor.version)
                },
            ).tree,
        )
    }
}

enum ModsControlRequest {
    static let shutdown = ModsRequest(
        capability: ModsControl.capability,
        method: ModsControl.shutdown.rawValue,
        id: 0,
    )
}

public actor ModsSession: ModsTransport {
    private struct Pending {
        let timer: Task<Void, Never>
        let reply: ModsReplyBox<ModsResponse>
    }

    private enum Phase {
        case idle
        case starting
        case running
        case ended
    }

    private let link: ModsLink
    private var phase = Phase.idle
    private var channel: ModsChannel?
    private var pending: [Int: Pending] = [:]
    private var nextID = 1
    private let hostcall = Locked(ModsHostcall.unsupported)
    private var pump: Task<Void, Never>?
    private var startTask: Task<Void, any Error>?
    private var settleHook: (@Sendable () async -> Void)?
    private var shutdownStarted = false

    init(link: ModsLink) {
        self.link = link
    }

    public func start() async throws(ModsSessionError) {
        if let startTask {
            do {
                try await startTask.value
            } catch {
                throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
            }
            return
        }

        let task = OwnedTask.start { try await self.open() }
        startTask = task
        do {
            try await task.value
        } catch {
            startTask = nil
            throw error as? ModsSessionError ?? .launchFailed(String(describing: error))
        }
    }

    nonisolated public func setHostcallHandler(_ handler: @escaping ModsHostcallHandler) {
        hostcall.withLock { $0 = handler }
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

    public func shutdown() async {
        guard !shutdownStarted else { return }

        shutdownStarted = true
        if phase == .running {
            _ = try? await request(ModsControlRequest.shutdown, deadline: .milliseconds(500))
        }
        guard let channel = end(.notRunning) else { return }

        await channel.close()
    }

    func settleTermination() async {
        await settleHook?()
    }

    private func open() async throws(ModsSessionError) {
        guard phase == .idle else { throw .notRunning }

        phase = .starting
        do {
            let channel = try await link.open()
            self.channel = channel
            settleHook = channel.settle
            phase = .running
            pump = OwnedTask.run { [weak self] in await self?.consume(channel.events) }
        } catch {
            phase = .ended
            throw error
        }
    }

    private func exchange(
        _ request: ModsRequest,
        frames: [(ModsFrameKind, [UInt8])],
        deadline: Duration,
    ) async throws(ModsSessionError) -> ModsResponse {
        guard phase == .running, let channel else { throw .notRunning }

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
        var sequence: [(ModsFrameKind, [UInt8])] = [(.request, ModsCodec.emit(outgoing.tree))]
        sequence.append(contentsOf: frames)
        let ordered = sequence

        let reply = ModsReplyBox<ModsResponse>()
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
                pending[id] = Pending(timer: timer, reply: reply)
                reply.install(continuation)
                if Task.isCancelled {
                    FireAndForget.run(priority: .userInitiated) { [weak self] in
                        await self?.cancel(id)
                    }
                }
                FireAndForget.run(priority: .userInitiated) { [weak self] in
                    guard let self else { return }

                    if await !write(ordered, id: id, channel: channel) {
                        await abandon(id)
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

    private func write(
        _ sequence: [(ModsFrameKind, [UInt8])],
        id: Int,
        channel: ModsChannel,
    ) async -> Bool {
        for (kind, payload) in sequence {
            guard pending[id] != nil else { return true }
            guard await channel.send(kind, payload) else { return false }
        }
        return true
    }

    private func receive(_ kind: ModsFrameKind, _ payload: [UInt8]) async {
        guard phase == .running else { return }

        switch kind {
        case .response:
            guard let tree = ModsCodec.parse(payload), let response = ModsResponse(tree) else {
                await terminate(.protocolViolation("The response frame is malformed."))
                return
            }

            settle(response.id, .success(response))

        case .hostcallRequest:
            guard let tree = ModsCodec.parse(payload),
                  let request = ModsRequest(tree),
                  request.abi == ModsABI.version else {
                await terminate(.protocolViolation("The hostcall frame is malformed."))
                return
            }

            let handler = hostcall.withLock { $0 }
            let channel = channel
            FireAndForget.run {
                let response = await handler(request)
                guard let channel else { return }

                let delivered = await channel.send(.hostcallResponse, ModsCodec.emit(response.tree))
                if !delivered {
                    await self.terminate(.notRunning)
                }
            }

        case .cancel, .hostcallResponse, .request, .transferBegin, .transferChunk, .transferEnd:
            await terminate(.protocolViolation("An unexpected frame kind arrived."))
        }
    }

    private func expire(_ id: Int) async {
        guard pending[id] != nil else { return }

        Log.shared.emit(
            "mods.helper.timeout",
            category: .mods,
            level: .error,
            message: "The helper did not answer in time.",
            fields: ["id": .integer(Int64(id))],
        )
        await terminate(.timeout)
    }

    private func cancel(_ id: Int) async {
        guard pending[id] != nil, let channel else { return }

        _ = await channel.send(.cancel, ModsCodec.emit(ModsCancel(id: id).tree))
        settle(id, .failure(.cancelled))
    }

    private func abandon(_ id: Int) async {
        settle(id, .failure(.notRunning))
        await terminate(.notRunning)
    }

    private func terminate(_ error: ModsSessionError) async {
        guard let channel = end(error) else { return }

        await channel.abort()
    }

    private func end(_ error: ModsSessionError) -> ModsChannel? {
        guard phase != .ended else { return nil }

        phase = .ended
        failPending(error)
        pump?.cancel()
        pump = nil
        let channel = channel
        self.channel = nil
        return channel
    }

    private func failPending(_ error: ModsSessionError) {
        let parked = pending.values
        pending.removeAll()
        for entry in parked {
            entry.timer.cancel()
            entry.reply.resolve(.failure(error))
        }
    }

    private func settle(_ id: Int, _ result: Result<ModsResponse, ModsSessionError>) {
        guard let entry = pending.removeValue(forKey: id) else { return }

        entry.timer.cancel()
        entry.reply.resolve(result)
    }

    private func consume(_ events: AsyncStream<ModsLinkEvent>) async {
        for await event in events {
            switch event {
            case let .frame(kind, payload):
                await receive(kind, payload)

            case let .failed(error):
                await terminate(error)
            }
        }
    }
}
