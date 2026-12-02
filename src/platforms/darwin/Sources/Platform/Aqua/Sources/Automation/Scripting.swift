import AppKit
import AquaApp
import Backend
import Foundation
import Macros
import Substrate

// periphery:ignore
@objc(TransformOperationCommand)
final class TransformOperationCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let action = ActionRequest(rawValue: commandDescription.commandName) else {
            ScriptFailure.unknownCommand.apply(to: self)
            return nil
        }

        let files = Self.fileURLs(directParameter)
        guard !files.isEmpty else {
            ScriptFailure.noFiles.apply(to: self)
            return nil
        }

        let destination = Self.fileURL(evaluatedArguments?["to"])
            ?? files[0].deletingLastPathComponent()
        let request = ActionExtensionRequest(action: action, fileURLs: files, destination: destination)

        suspendExecution()
        let reply = ScriptReply(command: self)
        FireAndForget.run { [request, reply] in
            let delegate: AppDelegate? = await MainActor.run { NSApp.delegate as? AppDelegate }
            guard let delegate else {
                await MainActor.run { reply.fail(.notRunning) }
                return
            }

            switch await delegate.model.automation(request) {
            case let .completed(outputs):
                await MainActor.run { reply.complete(outputs) }

            case .blocked:
                await MainActor.run { reply.fail(.blocked) }

            case let .failed(message):
                await MainActor.run { reply.fail(.failed(message)) }
            }
        }
        return nil
    }

    private static func fileURLs(_ value: Any?) -> [URL] {
        if let list = value as? [Any] {
            return list.compactMap(fileURL)
        }
        return fileURL(value).map { [$0] } ?? []
    }

    private static func fileURL(_ value: Any?) -> URL? {
        switch value {
        case let url as URL:
            url

        case let url as NSURL:
            url as URL

        case let text as String:
            text.isEmpty ? nil : URL(filePath: text)

        default:
            nil
        }
    }
}

@MemberwiseInit(access: "internal")
private struct ScriptReply: @unchecked Sendable {
    private let command: NSScriptCommand

    @MainActor
    func complete(_ outputs: [URL]) {
        command.resumeExecution(withResult: outputs)
    }

    @MainActor
    func fail(_ failure: ScriptFailure) {
        failure.apply(to: command)
        command.resumeExecution(withResult: NSAppleEventDescriptor.null())
    }
}

@MemberwiseInit(access: "private")
private struct ScriptFailure {
    let code: Int
    let message: String

    static let noFiles = Self(
        code: NSArgumentsWrongScriptError,
        message: "No files were given.",
    )
    static let notRunning = Self(
        code: NSReceiverEvaluationScriptError,
        message: "Transform is not ready to accept the request.",
    )
    static let blocked = Self(
        code: NSArgumentsWrongScriptError,
        message: "Transform needs a destination folder and access to it.",
    )
    static let unknownCommand = Self(
        code: NSArgumentsWrongScriptError,
        message: "Transform does not know this command.",
    )

    static func failed(_ message: String) -> Self {
        Self(code: -1_708, message: message)
    }

    func apply(to command: NSScriptCommand) {
        command.scriptErrorNumber = code
        command.scriptErrorString = message
    }
}
