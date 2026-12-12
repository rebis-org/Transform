public import Foundation
import Backend
import Dx

@MainActor
enum Input {
    static func fileURLs(from context: NSExtensionContext) async -> [URL] {
        let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }

        Logs.emit(
            "action.inputItem",
            category: .extensions,
            level: .debug,
            fields: [
                "items": .integer(Int64(items.count)),
                "attachments": .integer(Int64(providers.count)),
            ],
        )

        guard !providers.isEmpty else { return [] }

        let cap = max(1, StdKitExecutionPreferences.maxConcurrentProviderLoads)
        do {
            let resolved = try await boundedConcurrentMap(
                Array(providers.indices),
                maxConcurrentTasks: cap,
            ) { @MainActor index in
                await ItemProviderResolver.fileURL(from: providers[index])
            }

            return resolved.compactMap(\.self)
        } catch {
            return []
        }
    }
}

enum Refusal: Error, ErrorChain {
    case noSelection
    case multipleSelection
}

extension Refusal: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noSelection:
            #localized("action.noFiles")

        case .multipleSelection:
            #localized("action.selectSingleItem")
        }
    }
}

struct Policy: Sendable {
    func request(for fileURLs: [URL]) throws(Refusal) -> ActionExtensionRequest {
        guard let file = fileURLs.first else {
            throw Refusal.noSelection
        }
        guard fileURLs.count == 1 else {
            throw Refusal.multipleSelection
        }

        return ActionExtensionRequest(action: .open, fileURLs: [file])
    }
}

@MainActor
public final class ActionExtension: NSObject, @MainActor NSExtensionRequestHandling {
    private let policy = Policy()

    override init() {
        super.init()
        ProcessDiagnostics.startForExtension()
    }

    nonisolated public func beginRequest(with context: NSExtensionContext) {
        performSelector(onMainThread: #selector(handleRequest(_:)), with: context, waitUntilDone: false)
    }

    @MainActor
    @objc
    private func handleRequest(_ context: NSExtensionContext) {
        FireAndForget.onMain(priority: .userInitiated) {
            defer { ProcessDiagnostics.markCleanExit() }

            let fileURLs = await Input.fileURLs(from: context)
            guard !fileURLs.isEmpty else {
                Logs.emit("action.request.empty", category: .extensions, level: .debug)
                context.completeRequest(returningItems: nil)
                return
            }

            Logs.emit(
                "action.request.open",
                category: .extensions,
                level: .debug,
                fields: ["files": .integer(Int64(fileURLs.count))],
            )

            do {
                try self.handOff(self.policy.request(for: fileURLs), context: context)
            } catch {
                Logs.emit(
                    "action.request.failed",
                    category: .extensions,
                    level: .error,
                    message: failure("run the action request"),
                    error: error,
                )
                context.cancelRequest(withError: error)
            }
        }
    }

    private func handOff(_ request: ActionExtensionRequest, context: NSExtensionContext) {
        if Handoff().perform(request, category: .extensions) {
            Logs.emit("action.request.completed", category: .extensions, level: .debug)
            context.completeRequest(returningItems: nil)
        } else {
            context.cancelRequest(withError: HandoffError.handOffFailed)
        }
    }
}
