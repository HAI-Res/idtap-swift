// PKCE + state generation for the desktop sign-in flow.
//
// The server validates these before it will start the Google leg
// (idtap-platform/server/authRoutes.ts:53-58):
//   state:     base64url, 16...128 chars
//   challenge: base64url, exactly 43 chars  (base64url(sha256(x)) is always 43)
//   code:      base64url, non-empty         (B64URL_RE on /session/desktop/exchange)
// So the alphabet is `[A-Za-z0-9_-]` with NO padding anywhere. Node's
// `Buffer.toString('base64url')` strips '='; we do the same.

import Foundation
import CryptoKit

public enum PKCE {
    /// base64url with padding stripped — matches node's `Buffer.toString('base64url')`.
    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        // SecRandomCopyBytes would drag in Security on every platform; SystemRandomNumberGenerator
        // is a CSPRNG on Apple platforms and needs no import.
        var rng = SystemRandomNumberGenerator()
        for i in 0..<count { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        return Data(bytes)
    }

    /// 32 random bytes, base64url → 43 chars. Same shape as the Electron client's verifier.
    public static func codeVerifier() -> String { base64URL(randomBytes(32)) }

    /// 24 random bytes, base64url → 32 chars, inside the server's 16...128 window.
    public static func state() -> String { base64URL(randomBytes(24)) }

    /// `base64url(sha256(verifier))` over the verifier's UTF-8 bytes — the server hashes
    /// the *string* it received, not decoded bytes.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static let base64URLAlphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    /// Mirrors the server's `B64URL_RE.test(s)`.
    public static func isBase64URL(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { base64URLAlphabet.contains($0) }
    }

    /// Mirrors `validDesktopState`.
    public static func isValidState(_ s: String) -> Bool {
        s.count >= 16 && s.count <= 128 && isBase64URL(s)
    }

    /// Mirrors `validDesktopChallenge`.
    public static func isValidChallenge(_ s: String) -> Bool {
        s.count == 43 && isBase64URL(s)
    }
}
