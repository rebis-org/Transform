public import Foundation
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

    public static func isTrusted(
        peerPID: pid_t,
        expectedIdentifier: String,
        selfCode: SecCode? = nil,
    ) -> Bool {
        refusal(peerPID: peerPID, expectedIdentifier: expectedIdentifier, selfCode: selfCode) == nil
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
