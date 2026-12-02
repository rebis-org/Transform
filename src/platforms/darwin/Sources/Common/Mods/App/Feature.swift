import Foundation
import ModsABI

public enum ModsFeature {
    public static let abiVersion = ModsABI.version
    public static let manifestSchema = ModsABI.manifestSchema

    public static var isSupported: Bool {
        #if MODS_DISABLED
            false
        #else
            if #available(macOS 15, *) { true } else { false }
        #endif
    }
}

public enum ModsSmoke {
    public static func run() async -> Int32 {
        record("start")
        guard ModsFeature.isSupported else {
            report("Mods are disabled")
            record("disabled")
            return 2
        }
        guard let helper = ModsPaths.bundledHelper() else {
            report("helper is missing")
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
                report("hello status \(response.status.rawValue)")
                return 4
            }

            report("ok")
            record("ok")
            return 0
        } catch {
            await transport.shutdown()
            report("\(error)")
            record("error: \(error)")
            return 5
        }
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("mods-smoke: \(message)\n".utf8))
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
