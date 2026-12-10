public import Backend
public import Foundation
import Shared

public enum InstallStaging {
    public static let directoryPrefix = "transform-install-"
    public static let orphanLifetime: TimeInterval = 86_400

    @discardableResult
    public static func sweepOrphans(now: Date = Date()) -> Int {
        let swept = StaleFiles.remove(
            in: Temporary.directory(),
            matchingPrefix: directoryPrefix,
            olderThan: now.addingTimeInterval(-orphanLifetime),
            directoriesOnly: true,
        )
        if swept > 0 {
            Log.shared.meters.counter("browser.install.orphansSwept").increment(by: Int64(swept))
            Logs.emit(
                "browser.install.orphansSwept",
                category: .browser,
                level: .debug,
                message: "Reclaimed install staging directories left by dead processes.",
                fields: ["count": .integer(Int64(swept))],
            )
        }
        return swept
    }
}

#if canImport(AppKit)
    import AppKit
    import Macros
    import Substrate

    public enum InstallError: Error, LocalizedError, Sendable {
        case missingBundle
        case alreadyInstalled

        public var errorDescription: String? {
            switch self {
            case .missingBundle:
                "The application bundle was not found after extraction."

            case .alreadyInstalled:
                "An item with this name already exists in Applications."
            }
        }
    }

    @Client
    public struct InstallApplicationClient: Sendable {
        public var install: @Sendable (_ stagedBundle: URL) async throws -> URL
    }

    extension InstallApplicationClient {
        public static let liveValue = Self { bundle in
            let fileManager = FileManager.default
            let target = URL(filePath: "/Applications", directoryHint: .isDirectory)
                .appending(path: bundle.lastPathComponent, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: bundle.fileSystemPath) else {
                throw InstallError.missingBundle
            }
            guard !fileManager.fileExists(atPath: target.fileSystemPath) else {
                throw InstallError.alreadyInstalled
            }

            try fileManager.copyItem(at: bundle, to: target)
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([target])
            }
            return target
        }
    }
#else
    public struct InstallApplicationClient: Sendable {
        public var install: @Sendable (_ stagedBundle: URL) async throws -> URL

        public static let liveValue = Self { _ in URL(filePath: "/") }
    }
#endif

extension BrowserModel {
    public func installApplication(_ entry: Entry) {
        #if canImport(AppKit)
            guard entry.isApplicationBundle,
                  let archiveURL = state.archiveURL,
                  let format = state.format
            else { return }

            let execute = archiveBackend.execute
            let password = state.password
            let install = installer.install
            let execution = Execution.from(settings.execution.value)
            registry.spawn(.install, priority: .userInitiated) { [weak self] in
                do {
                    try await Logs.withSpan("browser.install", category: .browser) { _ in
                        let fileManager = FileManager.default
                        let staging = Temporary.directory()
                            .appending(
                                path: InstallStaging.directoryPrefix.appending(UUID().uuidString),
                                directoryHint: .isDirectory,
                            )
                        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                        defer { try? fileManager.removeItem(at: staging) }

                        var options = ArchiveOperationOptions()
                        options.zipExtraction.password = password
                        _ = try await execute(
                            .unarchive(
                                format: format,
                                source: archiveURL,
                                destination: staging,
                                options: options,
                                execution: execution,
                            ),
                            nil,
                            nil,
                        )

                        let bundle = staging.appending(
                            path: entry.path,
                            directoryHint: entry.isDirectory ? .isDirectory : .notDirectory,
                        )
                        let stagedRoot = staging.standardizedFileURL.fileSystemPath
                        let normalizedBundle = bundle.standardizedFileURL.fileSystemPath
                        guard bundle.pathExtension == "app",
                              Path(stagedRoot)?.contains(normalizedBundle) == true
                        else {
                            throw InstallError.missingBundle
                        }

                        _ = try await install(bundle)
                    }
                } catch {
                    Logs.emit(
                        "browser.install.failed",
                        category: .browser,
                        level: .error,
                        message: failure("install application"),
                        error: error,
                    )
                    await self?.receiveInstallFailed(error)
                }
            }
        #endif
    }

    #if canImport(AppKit)
        private func receiveInstallFailed(_ error: any Error) {
            let message = (error as? InstallError)?.errorDescription ?? error.localizedDescription
            BrowserTransition.noteInstallFailed(&state, message: message)
        }
    #endif
}
