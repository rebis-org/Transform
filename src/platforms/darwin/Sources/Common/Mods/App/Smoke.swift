import Foundation
import ModsABI

public enum ModsSmoke {
    public static func run() async -> Int32 {
        record("start")
        guard ModsFeature.isSupported else {
            FileHandle.standardError.write(Data("mods-smoke: Mods are disabled\n".utf8))
            record("disabled")
            return 2
        }
        guard let helper = ModsPaths.bundledHelper() else {
            FileHandle.standardError.write(Data("mods-smoke: helper is missing\n".utf8))
            record("missing")
            return 3
        }

        let transport = ModsSession(executable: helper)
        do {
            try await transport.start()
            record("spawned")
            let response = try await transport.request(ModsHandshake.request, deadline: .seconds(2))
            await transport.shutdown()
            guard response.status == .ok else {
                FileHandle.standardError.write(Data("mods-smoke: hello status \(response.status.rawValue)\n".utf8))
                return 4
            }

            FileHandle.standardError.write(Data("mods-smoke: ok\n".utf8))
            record("ok")
            return 0
        } catch {
            await transport.shutdown()
            FileHandle.standardError.write(Data("mods-smoke: \(error)\n".utf8))
            record("error: \(error)")
            return 5
        }
    }

    private static func record(_ result: String) {
        let url = ModsPaths.defaultRoot
            .deletingLastPathComponent()
            .appending(path: "mods-smoke.result", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            try Data(result.utf8).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(
                Data("mods-smoke: could not record the result: \(error)\n".utf8),
            )
        }
    }
}
