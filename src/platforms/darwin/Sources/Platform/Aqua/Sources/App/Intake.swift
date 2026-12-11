public import Backend
import Foundation
import Operations
import Platform
import Shared
import Substrate

extension AquaAppModel {
    public func actionExtension(_ request: ActionExtensionRequest) {
        bookmarkStore.storeBookmarks(request)
        guard request.action != .open else {
            openFileSystemURLs(request.resolvedSourceURLs)
            return
        }

        let flows = ExtensionFlow.flows(for: request)
        guard !flows.isEmpty else { return }

        pendingExtensionFlows.append(contentsOf: flows)
        dequeueExtensionFlow()
    }

    public func automation(_ request: ActionExtensionRequest) async -> AutomationOutcome {
        bookmarkStore.storeBookmarks(request)
        guard request.action != .open else {
            openFileSystemURLs(request.resolvedSourceURLs)
            return .completed([])
        }

        var outputs: [URL] = []
        for flow in ExtensionFlow.flows(for: request) {
            guard let kind = flow.presentation.operationKind else { continue }

            for batch in flow.sourceBatches {
                switch await runWithoutSheet(kind: kind, sources: batch, destination: flow.destination) {
                case let .completed(url):
                    outputs.append(url)

                case .blocked:
                    return .blocked

                case let .failed(message):
                    return .failed(message)
                }
            }
        }
        return .completed(outputs)
    }

    private func runWithoutSheet(
        kind: OperationKind,
        sources: [URL],
        destination: URL?,
    ) async -> AutomationStep {
        guard let destination, Self.isWritable(destination) else { return .blocked }

        let model = makeOperationModel(kind: kind)
        model.setSources(sources)
        model.setDestination(destination)
        guard model.canRun else { return .failed(#localized("automation.failed")) }

        let declaration = AutomationDeclaration()
        model.onDeclared = { declaration.declare($0) }
        model.onBlocked = { _ in declaration.block() }
        inFlightAutomation.append(model)
        defer { inFlightAutomation.removeAll { $0 === model } }

        model.run()
        guard let id = await declaration.waitForTask() else { return .blocked }
        guard let completion = await taskCenter.completion(of: id) else {
            return .failed(#localized("automation.failed"))
        }
        guard completion.didSucceed, let output = completion.destination else {
            return .failed(completion.message ?? #localized("automation.failed"))
        }

        return .completed(output)
    }

    public func dequeueExtensionFlow() {
        let occupied = Set(
            Self.operationSlots.compactMap { slot in slot.get(self) == nil ? nil : slot.kind },
        )
        guard let flow = ExtensionFlow.nextInstallable(in: &pendingExtensionFlows, occupied: occupied) else {
            return
        }

        install(flow)
    }

    private func install(_ flow: ExtensionFlow) {
        guard let kind = flow.presentation.operationKind else {
            presentBrowserModel()
            return
        }

        let model = makeOperationModel(kind: kind)
        for slot in Self.operationSlots where slot.kind == kind {
            slot.set(self, model)
        }
        for batch in flow.sourceBatches {
            model.setSources(batch)
        }
        guard let destination = flow.destination else {
            if flow.runsAutomatically {
                model.run()
            }
            return
        }

        model.setDestination(destination)
        guard flow.runsAutomatically else { return }

        if Self.isWritable(destination) {
            model.run()
            return
        }

        let directory = WriteScope.isDirectory(destination)
            ? destination
            : destination.deletingLastPathComponent()
        let ensureAccess = folderAccess.ensureAccess
        let refusal = OperationError(
            title: #localized("error.folderAccessRequired"),
            message: #localized("operation.unarchive.folderAccessRequired"),
        )
        registry.spawn(.folderAccess) { [model] in
            guard await ensureAccess(directory) else {
                await model.presentError(refusal)
                return
            }

            await model.run()
        }
    }

    private static func isWritable(_ destination: URL) -> Bool {
        WriteScope.isWritable(WriteScope.directory(for: destination))
    }
}
