public import Backend
public import Design
public import Foundation
public import Shared
import Macros

@MemberwiseInit
@MemberwiseEquatable
public struct VolumeCapacity: Equatable, Sendable {
    public var total: Measurement<UnitInformationStorage>?
    public var available: Measurement<UnitInformationStorage>?
}

@MemberwiseInit
@MemberwiseEquatable
public struct OperationState: Equatable, Sendable {
    public var capabilities: Capabilities
    public var sources: [URL] = []
    public var format: Format?
    public var options: ArchiveOperationOptions
    public var destination: URL?
    public var encryption: ArchiveEncryption?
    public var capacity: VolumeCapacity?
    public var notice: OperationNotice?
    public var errors: ErrorQueue = .init()
    public var terminalOutcome: OperationOutcome?
    public var configurationID: UUID?

    var pending: TaskProgressSnapshot?
    var lastAppliedPhase: TaskPhase?
    var starting: Bool = false
}

extension ArchiveOperationOptions {
    var credential: String? {
        let value = zipExtraction.password ?? encryption?.password
        return value?.isEmpty == false ? value : nil
    }
}

public enum OperationTransition {
    public static func updateCapabilities(_ matrix: Capabilities, kind: OperationKind, _ state: inout OperationState) {
        state.capabilities = matrix
        state.notice = gateNotice(kind, state)
    }

    public static func setSources(_ urls: [URL], kind: OperationKind, _ state: inout OperationState) {
        let isRunning = state.pending?.phase == .running
        guard !isRunning, !state.starting, !urls.isEmpty else { return }

        let selected = kind.limited(urls)
        if selected.contains(where: { !kind.acceptsDirectories && WriteScope.isDirectory($0) }) {
            state.sources = []
            state.destination = nil
            state.encryption = nil
            state.capacity = nil
            state.notice = .directoryRejected(kind)
            return
        }
        state.sources = selected
        if kind.detectsFormat {
            state.format = selected.first.flatMap(Format.init(url:))
        }
        state.destination = nil
        state.encryption = nil
        state.capacity = nil
        state.notice = gateNotice(kind, state)
    }

    public static func requiresPassword(_ state: borrowing OperationState) -> Bool {
        guard state.encryption?.isEncrypted == true else { return false }

        return state.options.credential == nil
    }

    public static func showsPassword(_ state: borrowing OperationState) -> Bool {
        guard state.encryption == .clear else { return true }

        return state.options.credential != nil
    }

    public static func offersSubset(_ state: borrowing OperationState) -> Bool {
        guard case .encrypted(readableEntries: true) = state.encryption else { return false }

        return requiresPassword(state)
    }

    public static func setDestination(_ url: URL?, _ state: inout OperationState) {
        let isRunning = state.pending?.phase == .running
        guard !isRunning, !state.starting, let url else { return }

        state.destination = url
        state.capacity = nil
    }

    public static func requestDestinationThenRun(_ url: URL?, kind: OperationKind, _ state: inout OperationState) {
        guard let url else { return }

        state.destination = url
        if kind == .unarchive {
            state.capacity = nil
        }
    }

    public static func applyTaskSnapshot(
        _ snapshot: consuming TaskProgressSnapshot,
        kind: OperationKind,
        _ state: inout OperationState,
    ) {
        let phase = snapshot.phase
        let detail = snapshot.detail
        let previousPhase = state.lastAppliedPhase
        state.lastAppliedPhase = phase
        state.pending = snapshot

        if phase.isTerminal {
            state.terminalOutcome = nil
        }

        guard previousPhase != phase else { return }

        switch phase {
        case .completed, .warning:
            state.notice = .completed(kind, output: detail)
            state.terminalOutcome = .completed

        case .failed:
            state.errors.present(OperationError(
                title: #localized("common.operationFailed"),
                message: detail ?? "",
            ))
            state.terminalOutcome = .failed

        case .suspended:
            state.terminalOutcome = .suspended

        case .canceled:
            state.notice = .canceled

        default:
            break
        }
    }

    public static func setCapacity(_ capacity: VolumeCapacity, _ state: inout OperationState) {
        state.capacity = capacity
    }

    public static func beginRun(_ state: inout OperationState) {
        state.starting = true
        state.lastAppliedPhase = nil
        state.terminalOutcome = nil
    }

    public static func endRun(_ state: inout OperationState) {
        state.starting = false
    }

    public static func presentError(_ error: OperationError, _ state: inout OperationState) {
        state.errors.present(error)
    }

    public static func dismissError(_ state: inout OperationState) {
        state.errors.dismiss()
    }

    public enum RunBlocker: Equatable {
        case missingSource
        case gate
        case needsDestination
    }

    public static func runBlocker(_ kind: OperationKind, _ state: borrowing OperationState) -> RunBlocker? {
        guard !state.sources.isEmpty, state.format != nil else { return .missingSource }

        if gateReason(kind, state) != nil { return .gate }
        if state.destination == nil { return .needsDestination }
        return nil
    }

    public static func noteRunRequested(_ state: inout OperationState) {
        state.notice = nil
        state.lastAppliedPhase = nil
        state.terminalOutcome = nil
    }

    static func gateReason(_ kind: OperationKind, _ state: borrowing OperationState) -> Capabilities.GateReason? {
        guard let format = state.format else { return nil }

        return state.capabilities.gate(kind.workflow, format)
    }

    public static func gateNotice(_ kind: OperationKind, _ state: borrowing OperationState) -> OperationNotice? {
        guard let format = state.format, let reason = state.capabilities.gate(kind.workflow, format) else { return nil }

        return switch reason {
        case .unsupportedFormat:
            .gateUnavailable(kind)

        case let .singleFileWorkflow(workflow):
            .singleFileFormat(workflow)

        case let .note(note):
            .capabilityNote(note)
        }
    }
}

extension ArchiveEncryption {
    var isEncrypted: Bool {
        if case .encrypted = self { true } else { false }
    }
}
