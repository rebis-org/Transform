import ModsABI
import Substrate

actor ModsFallbackLink: ModsLink {
    private let buildPrimary: @Sendable () -> any ModsLink
    private let buildSecondary: @Sendable () -> any ModsLink
    private var inner: any ModsLink?

    init(
        primary: @escaping @Sendable () -> any ModsLink,
        secondary: @escaping @Sendable () -> any ModsLink,
    ) {
        buildPrimary = primary
        buildSecondary = secondary
    }

    func open() async throws(ModsSessionError) -> AsyncStream<ModsLinkEvent> {
        do {
            return try await start(buildPrimary)
        } catch {
            Log.shared.emit(
                "mods.transport.demoted",
                category: .mods,
                level: .warning,
                message: String(describing: error),
            )
        }
        return try await start(buildSecondary)
    }

    func send(_ kind: ModsFrameKind, payload: [UInt8]) async -> Bool {
        guard let inner else { return false }

        return await inner.send(kind, payload: payload)
    }

    func abort() async {
        await inner?.abort()
    }

    func close() async {
        await inner?.close()
        inner = nil
    }

    private func start(_ build: @Sendable () -> any ModsLink) async throws(ModsSessionError) -> AsyncStream<ModsLinkEvent> {
        let link = build()
        do {
            let events = try await link.open()
            inner = link
            return events
        } catch {
            await link.close()
            throw error
        }
    }
}
