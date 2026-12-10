public import Backend
public import Shared
package import Foundation
import Macros
import Substrate

@MemberwiseInit(access: "package")
@MainActor
package final class OperationSheetScheduler {
    @MemberwiseInit
    package struct Slot {
        package let kind: OperationKind
        package let model: OperationModel?
    }

    private let clock: ClockClient
    private let registry: TaskRegistry<RegistryKey> = TaskRegistry()

    private var handledTerminals: Set<TaskID> = []
    private var surfacedCompletions: Set<TaskID> = []

    private enum RegistryKey: Hashable, Sendable {
        case presentationHold(OperationKind)
    }

    package func syncSheets(
        slots: [Slot],
        tasks: borrowing KeyedArray<TaskProgressSnapshot>,
        onTerminal: (OperationKind, TaskID, OperationOutcome) -> Void,
        onFirstCompletion: ((OperationKind, TaskID, URL) -> Void)? = nil,
    ) {
        let live = Set(tasks.elements.map(\.id))
        handledTerminals.formIntersection(live)
        surfacedCompletions.formIntersection(live)

        for slot in slots {
            guard let model = slot.model,
                  let id = model.activeTaskID,
                  let snapshot = tasks[id: id]
            else { continue }

            let phase = snapshot.phase
            let detail = snapshot.detail
            model.applyTaskSnapshot(snapshot)

            if phase.isTerminal,
               let outcome = model.state.terminalOutcome,
               handledTerminals.insert(id).inserted {
                onTerminal(slot.kind, id, outcome)
            }

            if phase.isTerminal, model.state.terminalOutcome == .completed {
                let produced = snapshot.destination ?? detail.map {
                    let directoryHint: URL.DirectoryHint = slot.kind == .unarchive || slot.kind == .decompress
                        ? .isDirectory
                        : .notDirectory
                    return URL(filePath: $0, directoryHint: directoryHint)
                }
                if let produced, surfacedCompletions.insert(id).inserted {
                    onFirstCompletion?(slot.kind, id, produced)
                }
            }
        }
    }

    package func terminate(
        _ kind: OperationKind,
        taskID: TaskID,
        outcome: OperationOutcome,
        clear: @escaping @MainActor (OperationKind, TaskID) -> Void,
    ) {
        switch outcome {
        case .completed:
            let clock = clock
            registry.spawn(.presentationHold(kind), priority: .utility) {
                try? await clock.sleep(.seconds(1.2))
                await clear(kind, taskID)
            }

        case .failed, .suspended:
            clear(kind, taskID)
        }
    }
}

package struct OperationSlot<State>: Sendable {
    package let kind: OperationKind
    package let get: @MainActor @Sendable (State) -> OperationModel?
    package let set: @MainActor @Sendable (State, OperationModel?) -> Void

    @MainActor
    package init(
        kind: OperationKind,
        keyPath: ReferenceWritableKeyPath<State, OperationModel?>,
    ) where State: AnyObject {
        self.kind = kind
        get = { state in state[keyPath: keyPath] }
        set = { state, model in state[keyPath: keyPath] = model }
    }
}

@MemberwiseInit(access: "package")
@MainActor
package struct OperationEnvironment {
    package let settings: AppSettingsModel
    package let taskCenter: TaskCenter
    package let panel: PanelClient
    package let mods: ModsClient
    package let folderAccess: FolderAccessClient
    package let volumeCapacity: VolumeCapacityClient
    package let archiveBackend: ArchiveBackendClient
    package let uuid: UUIDClient
}

@MainActor
package enum OperationSlots {
    package static func makeModel(
        kind: OperationKind,
        capabilities: Capabilities?,
        onDismiss: @escaping @MainActor (OperationKind) -> Void,
        environment: OperationEnvironment,
    ) -> OperationModel {
        let model = OperationModel(
            kind: kind,
            capabilities: capabilities ?? Capabilities(formats: []),
            settings: environment.settings,
            taskCenter: environment.taskCenter,
            panel: environment.panel,
            mods: environment.mods,
            folderAccess: environment.folderAccess,
            volumeCapacity: environment.volumeCapacity,
            probe: .live(environment.archiveBackend),
            uuid: environment.uuid,
        )
        let taskCenter = environment.taskCenter
        model.onRequest = { request in
            func logRejection(_ rejection: TaskCenterRejection, intent: String) {
                Logs.emit(
                    "operations.request.rejected",
                    category: .operations,
                    level: .notice,
                    fields: [
                        "intent": .text(intent),
                        "reason": .text(String(describing: rejection)),
                    ],
                )
            }

            switch request {
            case let .run(task):
                if case let .rejected(reason) = taskCenter.run(task) {
                    logRejection(reason, intent: "run")
                }

            case let .suspend(id):
                if case let .rejected(reason) = taskCenter.suspend(id: id) {
                    logRejection(reason, intent: "suspend")
                }

            case let .cancel(id):
                if case let .rejected(reason) = taskCenter.requestCancel(id: id) {
                    logRejection(reason, intent: "cancel")
                }
            }
        }
        model.onDismissRequest = { onDismiss(kind) }
        return model
    }

    package static func applyCapabilities<State>(
        _ matrix: Capabilities,
        to state: State,
        slots: [OperationSlot<State>],
    ) {
        for slot in slots {
            slot.get(state)?.updateCapabilities(matrix)
        }
    }
}
