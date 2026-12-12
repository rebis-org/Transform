import Backend

struct Reloader: Sendable {
    // periphery:ignore
    private let observers: [Doorbell.Observer]

    init(
        _ doorbells: [Doorbell],
        onChange: @escaping @MainActor @Sendable () -> Void,
    ) {
        observers = doorbells.map { Doorbell.Observer($0, callback: onChange) }
    }
}
