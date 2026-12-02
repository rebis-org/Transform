import Macros

public enum DerivedStateStage: Int, Comparable, Sendable {
    case menuSnapshot = 0
    case menuShortcuts = 1
    case menuLocale = 2
    case dock = 3

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

@MainActor
@MemberwiseInit(access: "public")
public struct DerivedState<Model, Value: Hashable> {
    public let stage: DerivedStateStage
    public let read: (Model) -> Value
    public let apply: (Model, Value) -> Void

    public func erased() -> ErasedDerivedState<Model> {
        var hasValue = false
        var last: Value?
        return ErasedDerivedState(stage: stage) { model in
            let value = read(model)
            if hasValue, last == value { return }

            hasValue = true
            last = value
            apply(model, value)
        }
    }
}

@MainActor
@MemberwiseInit(access: "public")
public struct ErasedDerivedState<Model> {
    public let stage: DerivedStateStage
    public let visit: (Model) -> Void
}

@MainActor
public final class DerivedStateRegistry<Model> {
    private let sinks: [ErasedDerivedState<Model>]

    public init(_ sinks: [ErasedDerivedState<Model>]) {
        self.sinks = sinks.sorted { $0.stage < $1.stage }
    }

    public func apply(_ model: borrowing Model) {
        for sink in sinks {
            sink.visit(model)
        }
    }
}
