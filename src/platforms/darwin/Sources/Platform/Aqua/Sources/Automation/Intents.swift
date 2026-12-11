import AppIntents
import AppKit
import AquaApp
import Backend
import Foundation

enum AutomationError: Error, CustomLocalizedStringResourceConvertible {
    case noFiles
    case appNotRunning
    case blocked
    case failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noFiles:
            "No files were given."

        case .appNotRunning:
            "Transform is not ready to accept the request."

        case .blocked:
            "Transform needs a destination folder and access to it."

        case .failed:
            "The operation did not finish."
        }
    }
}

protocol OperationIntent: AppIntent {
    static var action: ActionRequest { get }

    var files: [IntentFile] { get }
}

@MainActor
extension OperationIntent {
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await submit(files)
        return .result(value: outputs.map { IntentFile(fileURL: $0) })
    }

    private func submit(_ files: [IntentFile]) async throws -> [URL] {
        let urls = files.compactMap(\.fileURL)
        guard !urls.isEmpty else { throw AutomationError.noFiles }
        guard let delegate = NSApp.delegate as? AppDelegate else { throw AutomationError.appNotRunning }

        for url in urls {
            _ = url.startAccessingSecurityScopedResource()
        }
        let request = ActionExtensionRequest(
            action: Self.action,
            fileURLs: urls,
            destination: urls.first?.deletingLastPathComponent(),
        )
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }

        switch await delegate.model.automation(request) {
        case let .completed(outputs):
            return outputs

        case .blocked:
            throw AutomationError.blocked

        case .failed:
            throw AutomationError.failed
        }
    }
}

struct ArchiveIntent: OperationIntent {
    static let action: ActionRequest = .archive
    static let title: LocalizedStringResource = "operation.archive"
    // periphery:ignore
    static let description = IntentDescription("command.createArchiveSelectedSources")
    static let openAppWhenRun = true

    @Parameter(title: "automation.files")
    var files: [IntentFile]
}

struct UnarchiveIntent: OperationIntent {
    static let action: ActionRequest = .unarchive
    static let title: LocalizedStringResource = "operation.unarchive"
    // periphery:ignore
    static let description = IntentDescription("command.unarchiveDestinationFolder")
    static let openAppWhenRun = true

    @Parameter(title: "automation.files")
    var files: [IntentFile]
}

struct CompressIntent: OperationIntent {
    static let action: ActionRequest = .compress
    static let title: LocalizedStringResource = "operation.compress"
    // periphery:ignore
    static let description = IntentDescription("command.compressSingleFile")
    static let openAppWhenRun = true

    @Parameter(title: "automation.files")
    var files: [IntentFile]
}

struct DecompressIntent: OperationIntent {
    static let action: ActionRequest = .decompress
    static let title: LocalizedStringResource = "operation.decompress"
    // periphery:ignore
    static let description = IntentDescription("command.decompressSingleCompressedFile")
    static let openAppWhenRun = true

    @Parameter(title: "automation.files")
    var files: [IntentFile]
}

struct TransformShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ArchiveIntent(),
            phrases: ["Archive in \(.applicationName)"],
            shortTitle: "operation.archive",
            systemImageName: "tray.and.arrow.down",
        )
        AppShortcut(
            intent: UnarchiveIntent(),
            phrases: ["Unarchive in \(.applicationName)"],
            shortTitle: "operation.unarchive",
            systemImageName: "tray.and.arrow.up",
        )
        AppShortcut(
            intent: CompressIntent(),
            phrases: ["Compress in \(.applicationName)"],
            shortTitle: "operation.compress",
            systemImageName: "square.and.arrow.down",
        )
        AppShortcut(
            intent: DecompressIntent(),
            phrases: ["Decompress in \(.applicationName)"],
            shortTitle: "operation.decompress",
            systemImageName: "square.and.arrow.up",
        )
    }
}
