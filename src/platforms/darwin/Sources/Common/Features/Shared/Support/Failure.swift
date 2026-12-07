public import Foundation
public import Substrate
import Macros

@MemberwiseInit
public struct OperationError: Error, ErrorChain, LocalizedError, Sendable, Identifiable {
    public let id: UUID = .init()
    public let title: String
    public let message: String
    public let underlyingError: (any Error & Sendable)?

    public var errorDescription: String? {
        message
    }
}

extension OperationError: Equatable {
    public static func == (lhs: OperationError, rhs: OperationError) -> Bool {
        lhs.title == rhs.title
            && lhs.message == rhs.message
            && lhs.underlyingError.map(String.init(describing:)) == rhs.underlyingError.map(String.init(describing:))
    }
}

public enum ClientFailure: Error, Sendable {
    case unavailable
}
