public import Foundation
import StdK
import Substrate

enum StdKitCryptoCause: Sendable {
    case wrongPassword
    case kdfLimit
    case passwordLifetime
    case unsupportedAlgorithm
}

public struct StdKitError: Error, ErrorChain, LocalizedError, Sendable {
    public enum Code: Sendable {
        case invalidCall
        case unsupportedOperation
        case insufficientCapacity
        case insufficientWorkspace
        case invalidData
        case passwordRequired
        case wrongPassword
        case cryptoKDFLimit
        case cryptoPasswordLifetime
        case cryptoUnsupportedAlgorithm
        case integrityFailure
        case ioFailure
        case rollbackFailure
        case resourceLimit
        case internalFailure
        case cancelled
        case conflict
        case invalidOutput
    }

    enum Detail: Sendable {
        case absent
        case context(String)
        case capacity(required: UInt64, available: UInt64)
        case downstream(UInt32?)
    }

    public let code: Code
    let detail: Detail

    private init(_ code: Code, _ detail: Detail = .absent) {
        self.code = code
        self.detail = detail
    }

    public var required: UInt64 {
        guard case let .capacity(required, _) = detail else { return 0 }

        return required
    }

    public var errorDescription: String? {
        switch sentence {
        case let .goal(goal):
            failure(goal, because: reason)

        case let .localized(key):
            LocalizationTable.string(key)
        }
    }

    private enum Sentence {
        case goal(String)
        case localized(String)
    }

    private var sentence: Sentence {
        switch code {
        case .invalidCall:
            .goal("validate the StdK call")

        case .unsupportedOperation:
            .goal("support the StdK operation")

        case .insufficientCapacity:
            .goal("fit the StdK output")

        case .insufficientWorkspace:
            .goal("size the StdK workspace")

        case .invalidData:
            .goal("read the input data")

        case .integrityFailure:
            .goal("verify the data integrity")

        case .ioFailure:
            .goal("complete the I/O")

        case .rollbackFailure:
            .goal("restore the previous file")

        case .resourceLimit:
            .goal("stay within the resource limit")

        case .internalFailure:
            .goal("complete the StdK operation")

        case .invalidOutput:
            .goal("produce the output")

        case .passwordRequired:
            .localized("error.cryptoPasswordRequired")

        case .wrongPassword:
            .localized("error.cryptoWrongPassword")

        case .cryptoKDFLimit:
            .localized("error.cryptoKDFLimit")

        case .cryptoPasswordLifetime:
            .localized("error.cryptoPasswordLifetime")

        case .cryptoUnsupportedAlgorithm:
            .localized("error.cryptoUnsupportedAlgorithm")

        case .cancelled:
            .localized("error.cancelled")

        case .conflict:
            .goal("resolve the StdK conflict")
        }
    }

    private var reason: String {
        switch detail {
        case .absent:
            "unspecified"

        case let .context(text):
            text

        case let .capacity(required, available):
            "requires at least \(required) bytes; \(available) available"

        case let .downstream(status):
            status.map { "downstream status \($0)" } ?? "unspecified"
        }
    }
}

extension StdKitError {
    public static func invalidCall(_ context: String) -> Self {
        .init(.invalidCall, .context(context))
    }

    public static func unsupportedOperation(_ message: String) -> Self {
        .init(.unsupportedOperation, .context(message))
    }

    public static func insufficientCapacity(required: UInt64, available: UInt64) -> Self {
        .init(.insufficientCapacity, .capacity(required: required, available: available))
    }

    public static func insufficientWorkspace(required: UInt64, available: UInt64) -> Self {
        .init(.insufficientWorkspace, .capacity(required: required, available: available))
    }

    public static func invalidData(_ context: String) -> Self {
        .init(.invalidData, .context(context))
    }

    public static func integrityFailure(_ context: String) -> Self {
        .init(.integrityFailure, .context(context))
    }

    public static func ioFailure(downstreamStatus: UInt32?) -> Self {
        .init(.ioFailure, .downstream(downstreamStatus))
    }

    public static func rollbackFailure() -> Self {
        .init(.rollbackFailure)
    }

    public static func resourceLimit(_ context: String) -> Self {
        .init(.resourceLimit, .context(context))
    }

    public static func internalFailure(_ context: String) -> Self {
        .init(.internalFailure, .context(context))
    }

    public static func invalidOutput(_ message: String) -> Self {
        .init(.invalidOutput, .context(message))
    }

    public static func passwordRequired() -> Self {
        .init(.passwordRequired)
    }

    public static func wrongPassword() -> Self {
        .init(.wrongPassword)
    }

    public static func cryptoKDFLimit() -> Self {
        .init(.cryptoKDFLimit)
    }

    public static func cryptoPasswordLifetime() -> Self {
        .init(.cryptoPasswordLifetime)
    }

    public static func cryptoUnsupportedAlgorithm() -> Self {
        .init(.cryptoUnsupportedAlgorithm)
    }

    public static func cancelled() -> Self {
        .init(.cancelled)
    }

    public static func conflict() -> Self {
        .init(.conflict)
    }
}

extension StdKitError {
    static func from(
        status: UInt32,
        context: String,
        required: UInt64 = 0,
        available: UInt64 = 0,
        downstreamStatus: UInt32? = nil,
        cryptoCause: StdKitCryptoCause? = nil,
        workspace: (required: UInt64, available: UInt64)? = nil,
        subject: StdKitID? = nil,
    ) -> Self {
        if let refusal = refusal(status: status, context: context, workspace: workspace, subject: subject) {
            return refusal
        }
        if let cryptoCause {
            return cryptoFailure(of: cryptoCause)
        }
        switch StdKitStatusCode(rawValue: status) {
        case .insufficientCapacity:
            return .insufficientCapacity(required: required, available: available)

        case .invalidCall:
            return .invalidCall(context)

        case .invalidData:
            return .invalidData(context)

        case .integrityFailure:
            return .integrityFailure(context)

        case .ioFailure:
            return .ioFailure(downstreamStatus: downstreamStatus)

        case .resourceLimit:
            return .resourceLimit(context)

        case .cancelled:
            return .cancelled()

        case .conflict:
            return .conflict()

        default:
            return .internalFailure(context)
        }
    }

    private static func refusal(
        status: UInt32,
        context: String,
        workspace: (required: UInt64, available: UInt64)?,
        subject: StdKitID?,
    ) -> Self? {
        switch StdKitStatusCode(rawValue: status) {
        case .unsupported:
            let named = subject.map { ", subject 0x\(Hex.encode($0.high))\(Hex.encode($0.low))" } ?? ""
            return .unsupportedOperation("StdK reported an unsupported operation\(named) during \(context).")

        case .insufficientCapacity where workspace != nil:
            return .insufficientWorkspace(
                required: workspace?.required ?? 0,
                available: workspace?.available ?? 0,
            )

        default:
            return nil
        }
    }

    private static func cryptoFailure(of cause: StdKitCryptoCause) -> Self {
        switch cause {
        case .wrongPassword:
            .wrongPassword()

        case .kdfLimit:
            .cryptoKDFLimit()

        case .passwordLifetime:
            .cryptoPasswordLifetime()

        case .unsupportedAlgorithm:
            .cryptoUnsupportedAlgorithm()
        }
    }
}

struct StdKitCallOutcome: Sendable {
    var status: UInt32
    var responseByteLength: UInt64
    var requiredCapacity: UInt64
    var availableCapacity: UInt64
    var downstreamStatus: UInt32
    var subject: StdKitID?
    var workspaceRequiredCapacity: UInt64?
    var workspaceAvailableCapacity: UInt64?
    var cryptoCause: StdKitCryptoCause?

    var ok: Bool {
        status == StdKitStatusCode.ok.rawValue
    }
}

enum DiagnosticSlot: Int, CaseIterable {
    case requiredCapacity = 0
    case availableCapacity = 1
    case downstreamStatus = 2
    case subject = 3
    case cryptoWrongPassword = 4
    case workspaceRequiredCapacity = 5
    case workspaceAvailableCapacity = 6
    case cryptoKDFLimit = 7
    case cryptoPasswordLifetime = 8
    case cryptoUnsupportedAlgorithm = 9

    static let ids: [StdKitID] = allCases.map(\.id)

    var id: StdKitID {
        switch self {
        case .requiredCapacity:
            .diagnosticRequiredCapacity

        case .availableCapacity:
            .diagnosticAvailableCapacity

        case .downstreamStatus:
            .diagnosticDownstreamStatus

        case .subject:
            .diagnosticSubject

        case .cryptoWrongPassword:
            .diagnosticCryptoWrongPassword

        case .workspaceRequiredCapacity:
            .diagnosticWorkspaceRequiredCapacity

        case .workspaceAvailableCapacity:
            .diagnosticWorkspaceAvailableCapacity

        case .cryptoKDFLimit:
            .diagnosticCryptoKDFLimit

        case .cryptoPasswordLifetime:
            .diagnosticCryptoPasswordLifetime

        case .cryptoUnsupportedAlgorithm:
            .diagnosticCryptoUnsupportedAlgorithm
        }
    }
}

extension StdKitCallOutcome {
    @unsafe
    init(status: UInt32, response: StdKitNodeRef?, children: [StdKitNodeRef]) {
        self = Self.decode(
            value: { slot in
                unsafe children.indices.contains(slot.rawValue) ? children[slot.rawValue].pointee.value_low : 0
            },
            high: { slot in
                unsafe children.indices.contains(slot.rawValue) ? children[slot.rawValue].pointee.value_high : 0
            },
        )
        self.status = status
        responseByteLength = unsafe response?.pointee.byte_length ?? 0
    }

    static func diagnostics(lows: [UInt64], highs: [UInt64]) -> Self {
        decode(
            value: { slot in lows.indices.contains(slot.rawValue) ? lows[slot.rawValue] : 0 },
            high: { slot in highs.indices.contains(slot.rawValue) ? highs[slot.rawValue] : 0 },
        )
    }

    private static func decode(
        value: (DiagnosticSlot) -> UInt64,
        high: (DiagnosticSlot) -> UInt64,
    ) -> Self {
        let subject = StdKitID(low: value(.subject), high: high(.subject))
        let workspaceRequired = value(.workspaceRequiredCapacity)
        return Self(
            status: 0,
            responseByteLength: 0,
            requiredCapacity: value(.requiredCapacity),
            availableCapacity: value(.availableCapacity),
            downstreamStatus: UInt32(truncatingIfNeeded: value(.downstreamStatus)),
            subject: subject.low == 0 && subject.high == 0 ? nil : subject,

            workspaceRequiredCapacity: workspaceRequired == 0 ? nil : workspaceRequired,
            workspaceAvailableCapacity: workspaceRequired == 0 ? nil : value(.workspaceAvailableCapacity),
            cryptoCause: cryptoCause(
                wrongPassword: value(.cryptoWrongPassword) != 0,
                kdfLimit: value(.cryptoKDFLimit) != 0,
                passwordLifetime: value(.cryptoPasswordLifetime) != 0,
                unsupportedAlgorithm: value(.cryptoUnsupportedAlgorithm) != 0,
            ),
        )
    }

    private static func cryptoCause(
        wrongPassword: Bool,
        kdfLimit: Bool,
        passwordLifetime: Bool,
        unsupportedAlgorithm: Bool,
    ) -> StdKitCryptoCause? {
        if unsupportedAlgorithm { return .unsupportedAlgorithm }
        if kdfLimit { return .kdfLimit }
        if passwordLifetime { return .passwordLifetime }
        if wrongPassword { return .wrongPassword }
        return nil
    }
}
