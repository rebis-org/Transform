public import ModsABI

public enum ModsSessionError: Error, Sendable, Equatable, CustomStringConvertible {
    case executableMissing
    case launchFailed(String)
    case notRunning
    case timeout
    case cancelled
    case protocolViolation(String)
    case ended(status: Int32, signalled: Bool)

    public var description: String {
        switch self {
        case .executableMissing:
            "The Mods helper executable is missing."

        case let .launchFailed(message):
            "The Mods helper could not start: \(message)"

        case .notRunning:
            "The Mods helper is not running."

        case .timeout:
            "The Mods helper did not answer in time."

        case .cancelled:
            "The call was cancelled."

        case let .protocolViolation(message):
            "The Mods helper violated the protocol: \(message)"

        case let .ended(status, signalled):
            switch signalled {
            case true:
                "The Mods helper stopped on signal \(status)."

            case false:
                "The Mods helper exited with status \(status)."
            }
        }
    }

    public var status: ModsStatus {
        switch self {
        case .executableMissing, .launchFailed, .notRunning:
            .unavailable

        case .timeout:
            .resourceLimit

        case .cancelled:
            .cancelled

        case let .ended(status, signalled):
            switch (signalled, status == ModsHelperExit.processBudget) {
            case (false, true):
                .resourceLimit

            default:
                .internalFailure
            }

        case .protocolViolation:
            .invalidData
        }
    }
}
