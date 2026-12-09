import Macros
import ModsABI
import Substrate

@MemberwiseInit(access: "internal")
struct ModsFallbackLink: ModsLink {
    private let primary: @Sendable () -> any ModsLink
    private let secondary: @Sendable () -> any ModsLink

    func open() async throws(ModsSessionError) -> ModsChannel {
        do {
            return try await primary().open()
        } catch {
            Log.shared.emit(
                "mods.transport.demoted",
                category: .mods,
                level: .warning,
                message: String(describing: error),
            )
        }
        return try await secondary().open()
    }
}
