import StdK
import Substrate

public enum StdKitABIValidator {
    public enum Outcome: Sendable, Equatable {
        case ok

        case structureHandshakeFailed(UInt32)

        case sessionBoundaryMissing
    }

    private static let proof: Locked<Outcome?> = Locked(nil)

    @discardableResult
    public static func validate() -> Outcome {
        provenOutcome()
    }

    static func ensure() throws {
        if let error = error(for: provenOutcome()) {
            throw error
        }
    }

    static func error(for outcome: Outcome) -> StdKitError? {
        switch outcome {
        case .ok:
            nil

        case let .structureHandshakeFailed(status):
            StdKitError.internalFailure(
                "StdK rejected a deliberately malformed envelope with status \(status); the loaded library does not enforce structure_size, so the binary artifacts are mismatched.",
            )

        case .sessionBoundaryMissing:
            StdKitError.unsupportedOperation(
                "The loaded StdK reports no gzip decode session; the session boundary is absent, so the binary artifacts are mismatched.",
            )
        }
    }

    private static func provenOutcome() -> Outcome {
        let (outcome, fresh) = proof.withLock { current -> (Outcome, Bool) in
            if let current {
                return (current, false)
            }
            let fresh = unsafe probe()
            current = fresh
            return (fresh, true)
        }
        if fresh {
            emit(for: outcome)
        }
        return outcome
    }

    private static func emit(for outcome: Outcome) {
        let error = error(for: outcome)
        switch outcome {
        case .ok:
            unsafe Logs.emit(
                "engine.handshake.ok",
                category: .engine,
                level: .debug,
                message: "StdK ABI handshake succeeded",
                fields: [
                    "nodeBytes": .integer(Int64(MemoryLayout<stdk_node>.size)),
                    "envelopeBytes": .integer(Int64(MemoryLayout<stdk_call_envelope>.size)),
                    "completionBytes": .integer(Int64(MemoryLayout<stdk_completion>.size)),
                ],
            )

        case let .structureHandshakeFailed(status):
            Logs.emit(
                "engine.handshake.structureFailed",
                category: .engine,
                level: .error,
                message: failure("validate StdK ABI handshake"),
                fields: ["status": .integer(Int64(status))],
                error: error,
            )

        case .sessionBoundaryMissing:
            Logs.emit(
                "engine.handshake.sessionBoundaryMissing",
                category: .engine,
                level: .error,
                message: failure("validate StdK session boundary"),
                error: error,
            )
        }
    }

    @unsafe
    private static func probe() -> Outcome {
        var envelope = unsafe stdk_call_envelope()
        unsafe envelope.structure_size = 0
        let status = unsafe stdk_call(&envelope)
        guard status == StdKitStatusCode.invalidCall.rawValue || status == StdKitStatusCode.unsupported.rawValue else {
            return .structureHandshakeFailed(status)
        }
        guard unsafe stdk_session_storage("gzip", "decode") > 0,
              unsafe stdk_session_storage("deflate", "decode") > 0
        else {
            return .sessionBoundaryMissing
        }

        return .ok
    }
}
