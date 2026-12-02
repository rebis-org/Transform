public enum Loadable<Value: Equatable & Sendable, Failure: Error & Equatable & Sendable>: Equatable, Sendable {
    case idle
    case loading
    case loaded(Value)
    case failed(Failure)

    public var value: Value? {
        if case let .loaded(value) = self { return value }

        return nil
    }

    public var failure: Failure? {
        if case let .failed(failure) = self { return failure }

        return nil
    }

    public var isLoading: Bool {
        if case .loading = self { return true }

        return false
    }
}
