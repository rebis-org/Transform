public import Foundation
import Macros
import Substrate

@CaseIdentifiable
public enum StdKitDigestAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case crc32 = "crc32"
    case xxh64 = "xxh64"
    case sha256 = "sha256"
    case hmacSha256 = "hmacSha256"

    private struct Descriptor {
        var displayName: String
        var profile: StdKitID
        var digestByteCount: Int
    }

    private var descriptor: Descriptor {
        switch self {
        case .crc32:
            Descriptor(displayName: "CRC32", profile: .crc32Profile, digestByteCount: 4)

        case .xxh64:
            Descriptor(displayName: "XXH64", profile: .xxh64Profile, digestByteCount: 8)

        case .sha256:
            Descriptor(displayName: "SHA-256", profile: .sha256Profile, digestByteCount: 32)

        case .hmacSha256:
            Descriptor(displayName: "HMAC-SHA-256", profile: .hmacSha256Profile, digestByteCount: 32)
        }
    }

    public var displayName: String { descriptor.displayName }

    var profile: StdKitID { descriptor.profile }

    public var digestByteCount: Int { descriptor.digestByteCount }

    public var requiresKey: Bool { self == .hmacSha256 }
}

extension StdKitClient {
    public func digest(
        _ algorithm: StdKitDigestAlgorithm,
        of payload: Data,
        key: String? = nil,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let secret = key ?? ""
        guard !algorithm.requiresKey || !secret.isEmpty else {
            throw StdKitError.invalidCall("The HMAC-SHA-256 digest needs a key.")
        }
        guard secret.count <= StdKitEncryptionOptions.maxPasswordLength else {
            throw StdKitError.invalidCall(
                "The key exceeds \(StdKitEncryptionOptions.maxPasswordLength) characters.",
            )
        }

        var plan = StdKitCallPlan(
            operation: .write,
            profile: algorithm.profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: [],
            usesPlanningBound: false,
        )
        defer { plan.zeroizeSecrets() }

        if algorithm.requiresKey {
            plan.params = [
                .bytes(.init(
                    family: StdKitParameterFamily.crypto,
                    ordinal: StdKitCryptoParameter.password,
                    data: Data(secret.utf8),
                    commands: StdKitCommandMask.all,
                    direction: .in,
                )),
            ]
        }

        return try unsafe Envelope.runDigest(
            plan: plan,
            digestByteCount: algorithm.digestByteCount,
            context: "\(algorithm.rawValue) digest",
            execution: execution,
        )
    }
}
