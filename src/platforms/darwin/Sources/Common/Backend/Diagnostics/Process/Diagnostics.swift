public import Dx

extension ProcessDiagnostics {
    public static func startForExtension() {
        LogPersistence.install()

        guard DiagnosticsCollection.shared.isEnabled else { return }

        NativeCrashCapture.install(role: .appExtension)
        MemoryRecorder.shared.install(
            MemoryRecorder.Configuration(role: .appExtension, isEnabled: true),
        )
    }

    public static func markCleanExit() {
        MemoryRecorder.shared.markCleanExit()
    }
}
