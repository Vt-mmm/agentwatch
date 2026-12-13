import Foundation
import Darwin
import Security
import CryptoKit

/// Who may read the saved Studio key over `StudioCredentialChannel`.
///
/// A release build of the app is signed with the fixed "Agent Watch Signing"
/// certificate (scripts/release.py), and `codesign --deep` signs the bundled
/// `agentwatch` helper with the same one. The server then pins the caller to
/// that certificate: it reads the peer's audit token from the socket, asks
/// Security for the caller's code and checks it against
/// `certificate leaf = H"<sha1 of this app's leaf>"`. A script, `nc` or any
/// other program of the same user that opens the socket itself gets nothing.
///
/// Limits, kept honest:
/// - The signed helper itself can still be started by any process of this
///   user, and it prints the key (that is its job for Claude Code, Codex and
///   Pi). Pinning removes the direct socket reader, not that path; only the
///   managed broker keeps the key out of agent tools.
/// - An ad hoc or unsigned build (developer `swift run`, Xcode debug) has no
///   certificate to pin, so it keeps the same-user check only.
public struct StudioCredentialCallerPolicy: Sendable {
    /// Code requirement the caller must satisfy; nil means same user only.
    public let requirement: String?

    public init(requirement: String?) { self.requirement = requirement }

    public static let sameUserOnly = StudioCredentialCallerPolicy(requirement: nil)

    /// Pins callers to the certificate that signed this running app, or
    /// `sameUserOnly` when the app has no signing certificate.
    public static func signedLikeThisApp() -> StudioCredentialCallerPolicy {
        guard let leaf = selfLeafCertificateSHA1() else { return .sameUserOnly }
        return StudioCredentialCallerPolicy(requirement: requirement(leafSHA1: leaf))
    }

    /// `certificate leaf = H"<40 hex>"`, or nil for anything but a SHA-1 hex digest.
    static func requirement(leafSHA1 hex: String) -> String? {
        let lower = hex.lowercased()
        guard lower.count == 40, lower.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "certificate leaf = H\"\(lower)\""
    }

    /// True when the peer on `client` may receive a key under this policy.
    /// Fails closed: no audit token, no code object or an invalid requirement
    /// all refuse.
    func allows(client: Int32) -> Bool {
        guard let requirement else { return true }
        guard let token = Self.peerAuditToken(client) else { return false }
        return Self.code(auditToken: token, satisfies: requirement)
    }

    static func peerAuditToken(_ fd: Int32) -> audit_token_t? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        // SOL_LOCAL (0) / LOCAL_PEERTOKEN (6) from <sys/un.h>.
        guard getsockopt(fd, 0, 0x006, &token, &length) == 0,
              length == socklen_t(MemoryLayout<audit_token_t>.size) else { return nil }
        return token
    }

    static func code(auditToken token: audit_token_t, satisfies text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        let tokenData = withUnsafeBytes(of: token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// SHA-1 (hex) of the leaf certificate that signed this process, or nil
    /// for ad hoc and unsigned code.
    static func selfLeafCertificateSHA1() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return leafCertificateSHA1(of: code)
    }

    static func leafCertificateSHA1(of code: SecCode) -> String? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        return sha1Hex(SecCertificateCopyData(leaf) as Data)
    }

    /// codesign names certificates by SHA-1; this is an identifier, not a security hash.
    static func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
