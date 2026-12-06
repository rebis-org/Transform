import Macros

@MemberwiseInit
public struct TransitionTable<Phase: Hashable & Sendable, Event: Hashable & Sendable>: Sendable {
    private let lookup: @Sendable (Phase, Event) -> Phase?
    private var report: @Sendable (String) -> Void = Violation.defaultReport

    public func next(for phase: Phase, event: Event) -> Phase? {
        lookup(phase, event)
    }

    public func require(for phase: Phase, event: Event) -> Phase {
        if let next = lookup(phase, event) {
            return next
        }
        report("Undefined transition: \(phase) × \(event)")
        return phase
    }
}

public enum Violation {
    public typealias Report = @Sendable (String) -> Void

    public static let defaultReport: Report = { message in
        #if DEBUG
            fatalError(message)
        #else
            Log.shared.emit(
                "contract.violation",
                category: .contract,
                level: .error,
                message: "Contract violation: \(message)",
            )
        #endif
    }
}
