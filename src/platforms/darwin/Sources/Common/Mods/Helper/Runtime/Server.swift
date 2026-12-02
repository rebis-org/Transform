public import Foundation
public import ModsABI
import Darwin
import LightweightCodeRequirements
import Security
import XPC

public enum ModsPeer {
    public enum Refusal: String, Sendable {
        case peerCodeUnverifiable = "The peer's code could not be verified."
        case selfCodeUnverifiable = "The service's own code could not be verified."
        case identityMismatch = "The peer is not this application's signature."
        case notHardened = "The peer does not run with the hardened runtime."
    }

    private enum Team: Equatable {
        case unsigned
        case identifier(String)
    }

    private struct Identity {
        let team: Team
        let identifier: String?
        let flags: SecCodeSignatureFlags
    }

    @available(macOS 26.0, *)
    public static func sessionRequirement(identifier: String) -> XPCPeerRequirement? {
        guard let requirement = try? ProcessCodeRequirement.allOf(requirement: {
            TeamIdentifierMatchesCurrentProcess()
            SigningIdentifier(identifier)
            ProcessCodeSigningFlags.isSuperset(of: [.isHardenedRuntimeEnforced])
        }) else { return nil }

        return .codeRequirement(requirement)
    }

    public static func refusal(
        peerPID: pid_t,
        expectedIdentifier: String,
        selfCode: SecCode? = nil,
    ) -> Refusal? {
        guard let peer = code(at: peerPID) else { return .peerCodeUnverifiable }

        let selfReference: SecCode
        if let selfCode {
            selfReference = selfCode
        } else {
            var own: SecCode?
            guard SecCodeCopySelf([], &own) == errSecSuccess, let own else { return .selfCodeUnverifiable }

            selfReference = own
        }

        guard let selfIdentity = identity(of: selfReference) else { return .selfCodeUnverifiable }

        switch selfIdentity.team {
        case .unsigned:
            return nil

        case .identifier:
            guard let peerIdentity = identity(of: peer) else { return .peerCodeUnverifiable }
            guard peerIdentity.team == selfIdentity.team, peerIdentity.identifier == expectedIdentifier else {
                return .identityMismatch
            }
            guard peerIdentity.flags.contains(.runtime) else { return .notHardened }

            return nil
        }
    }

    private static func code(at pid: pid_t) -> SecCode? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid as CFNumber] as CFDictionary
        let status = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
        guard status == errSecSuccess, let code else { return nil }

        return code
    }

    private static func identity(of code: SecCode) -> Identity? {
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }

        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information,
        )
        guard status == errSecSuccess, let information else { return nil }

        let dictionary = information as NSDictionary
        return Identity(
            team: teamIdentifier(in: information).map(Team.identifier) ?? .unsigned,
            identifier: dictionary[kSecCodeInfoIdentifier] as? String,
            flags: SecCodeSignatureFlags(
                rawValue: (dictionary[kSecCodeInfoFlags] as? NSNumber)?.uint32Value ?? 0,
            ),
        )
    }

    private static func teamIdentifier(in information: CFDictionary) -> String? {
        let key = Unmanaged.passUnretained(kSecCodeInfoTeamIdentifier).toOpaque()
        guard let entry = CFDictionaryGetValue(information, key) else { return nil }

        return Unmanaged<CFString>.fromOpaque(entry).takeUnretainedValue() as String
    }
}

public enum ModsPosture {
    public enum Refusal: String, Sendable {
        case notSandboxed = "The process does not run under the application sandbox."
    }

    public static func refusal(environment: [String: String] = ProcessInfo.processInfo.environment) -> Refusal? {
        #if DEBUG
            if environment["MODS_POSTURE_SELFTEST"] == "1" { return nil }
        #endif
        guard isSandboxed else { return .notSandboxed }

        return nil
    }

    private static let isSandboxed: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }

        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        return (value as? Bool) == true
    }()
}

public final class ModsHelperServer {
    public let output: FileHandle
    public private(set) var shouldExit = false

    private let frames: FrameReader
    private let reducer: Reducer

    public init(
        input: FileHandle,
        output: FileHandle,
        hostVersion: String = ModsHostVersion.host,
        environment: [String: String] = ProcessInfo.processInfo.environment,
    ) {
        self.output = output
        let cancellation = ModsCancellation()
        let frames = FrameReader(input: input, cancellation: cancellation)
        self.frames = frames
        reducer = Reducer(
            cancellation: cancellation,
            frames: frames,
            output: output,
            environment: environment,
            hostVersion: hostVersion,
        )
    }

    public func handle(_ request: ModsRequest) -> ModsResponse {
        reducer.handle(request)
    }

    public func run() {
        ModsSignals.ignorePeerClosure()
        frames.start()

        while !shouldExit {
            guard let read = frames.take(matching: { _ in true }, until: .infinity) else { return }

            let effects: [Effect]
            switch read {
            case let .frame(kind, payload):
                effects = reducer.reduce(kind, payload)

            case let .refused(status, diagnostic):
                effects = [.respond(ModsResponse(id: 0, status: status, diagnostic: diagnostic)), .exit]

            case .end:
                return
            }
            perform(effects)
            enforceBudget()
        }
    }

    package func reduce(_ kind: ModsFrameKind, _ payload: [UInt8]) -> [Effect] {
        reducer.reduce(kind, payload)
    }

    private func enforceBudget() {
        guard let limits = reducer.installedLimits,
              limits[.processMemoryBytes] > 0,
              let footprint = Footprint.current(),
              footprint > UInt64(limits[.processMemoryBytes]) else { return }

        shouldExit = true
        exit(ModsHelperExit.processBudget)
    }

    private func perform(_ effects: [Effect]) {
        for effect in effects {
            switch effect {
            case let .respond(response):
                let payload = ModsCodec.emit(response.tree)
                let bytes: [UInt8]
                if payload.count > ModsWire.maxPayloadBytes {
                    let refusal = ModsResponse(
                        id: response.id,
                        status: .resourceLimit,
                        diagnostic: "The response exceeds the frame bound.",
                    )
                    bytes = ModsCodec.emit(refusal.tree)
                } else {
                    bytes = payload
                }
                if ModsFrame.write(kind: .response, payload: bytes, to: output) != nil {
                    shouldExit = true
                }

            case .exit:
                shouldExit = true
            }
        }
    }
}
