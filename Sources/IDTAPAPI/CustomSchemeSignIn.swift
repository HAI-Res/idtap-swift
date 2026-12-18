// iPad sign-in.
//
// The loopback path macOS uses does not exist on iOS: ASWebAuthenticationSession hands the
// app a callback URL, not a socket, and an app cannot bind a listening port the system
// browser will reach. So the code comes back through a registered URL scheme instead —
// which the server has to agree to, hence the allow-list added in
// idtap-platform PR #50 (`GET /auth/desktop?redirect=idtap://auth/callback&…`).
//
// Everything after the redirect is identical to the desktop flow: one-time code, 60 s TTL,
// single use, PKCE-bound at /session/desktop/exchange.
//
// The app must declare the scheme in its Info.plist:
//   CFBundleURLTypes → CFBundleURLSchemes → ["idtap"]

import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif

public enum NativeAuth {
    /// Must match the server's ALLOWED_DESKTOP_REDIRECTS entry exactly.
    public static let callbackURL = "idtap://auth/callback"
    public static let callbackScheme = "idtap"
}

/// The browser leg, abstracted so the flow can be tested without a device.
public protocol WebAuthenticating: AnyObject {
    /// Present `url`, and resolve with the callback URL the browser was redirected to.
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

public enum WebAuthError: Error, Equatable {
    case unavailable
    case cancelledByUser
    case stateMismatch
    case noCode
}

extension IDTAPClient {
    /// Sign in through a custom-scheme redirect. This is what iOS uses; on macOS the
    /// loopback path in `signIn()` is preferred because it needs no server allow-list
    /// entry and no URL scheme registration.
    public func signInUsingCustomScheme(using authenticator: WebAuthenticating) async throws -> SessionUser {
        let verifier = PKCE.codeVerifier()
        let challenge = PKCE.challenge(for: verifier)
        let state = PKCE.state()

        var comps = URLComponents(url: baseURL.appendingPathComponent("auth/desktop"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "redirect", value: NativeAuth.callbackURL),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "challenge", value: challenge),
        ]

        let callback = try await authenticator.authenticate(url: comps.url!,
                                                            callbackScheme: NativeAuth.callbackScheme)
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems ?? []).map { ($0.name, $0.value ?? "") })
        // Same reasoning as the loopback listener: a callback we did not start is not ours.
        guard query["state"] == state else { throw WebAuthError.stateMismatch }
        guard let code = query["code"], !code.isEmpty else { throw WebAuthError.noCode }
        return try await exchange(code: code, verifier: verifier)
    }
}

#if canImport(AuthenticationServices)
/// ASWebAuthenticationSession — the only way to run OAuth on iOS that Google will accept
/// (embedded webviews get `disallowed_useragent`), and it shares the Safari cookie jar so
/// a signed-in user usually just taps once.
public final class WebAuthenticationSessionAuthenticator: NSObject, WebAuthenticating,
                                                          ASWebAuthenticationPresentationContextProviding {
    /// Set by the app if the default anchor is wrong (multiple scenes, an external display).
    public var anchorProvider: (() -> ASPresentationAnchor)?
    private var session: ASWebAuthenticationSession?

    public override init() { super.init() }

    public func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        // Cancelling the calling task closes the browser sheet; its completion handler then
        // reports `.canceledLogin`, which ends the wait below.
        try await withTaskCancellationHandler {
            try await present(url: url, callbackScheme: callbackScheme)
        } onCancel: {
            DispatchQueue.main.async { self.session?.cancel() }
        }
    }

    private func present(url: URL, callbackScheme: String) async throws -> URL {
        let once = Once()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.main.async {
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                    guard once.claim() else { return }
                    if let callback { cont.resume(returning: callback); return }
                    if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                        cont.resume(throwing: WebAuthError.cancelledByUser); return
                    }
                    cont.resume(throwing: error ?? WebAuthError.unavailable)
                }
                session.presentationContextProvider = self
                // Keep the user's existing Safari session: signing in again on the iPad
                // should not mean typing a Google password on a touch keyboard.
                session.prefersEphemeralWebBrowserSession = false
                self.session = session
                if !session.start() {
                    if once.claim() { cont.resume(throwing: WebAuthError.unavailable) }
                }
            }
        }
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let anchorProvider { return anchorProvider() }
        #if canImport(UIKit)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
        #else
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }
}
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
