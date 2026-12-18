// The 127.0.0.1 listener that catches the OAuth redirect.
//
// Flow (mirrors idtap-platform/desktop/src/auth.mjs, which is the reference the server
// was written against): the app listens on an ephemeral loopback port, opens the system
// browser at /auth/desktop?port=…&state=…&challenge=…, Google bounces through the server,
// and the server redirects the browser to http://127.0.0.1:<port>/callback?code=…&state=…
//
// Anything on this machine can hit that port, so a state mismatch is *somebody else's*
// request, not a failed login: answer it 400 and keep waiting, or a port scan would
// cancel the real sign-in.

import Foundation
import Network

/// A callback the listener accepted. The sign-in flow does the token exchange and then
/// tells us how the browser tab should read.
public final class AuthCallback {
    public let code: String
    private let finish: (Bool) -> Void
    private var finished = false
    private let lock = NSLock()

    init(code: String, finish: @escaping (Bool) -> Void) {
        self.code = code
        self.finish = finish
    }

    /// Render the "you can close this tab" page (or the failure page) and close the listener.
    public func complete(success: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        finish(success)
    }
}

public enum LoopbackError: Error, Equatable {
    case listenerFailed(String)
    case timedOut
    case cancelled
}

/// One-shot guard for continuations resumed from a callback that can fire more than once.
final class Once: @unchecked Sendable {
    private var taken = false
    private let lock = NSLock()
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}

public final class LoopbackAuthListener: @unchecked Sendable {
    public static let defaultTimeout: TimeInterval = 5 * 60

    private let expectedState: String
    private let queue = DispatchQueue(label: "studio.swara.idtap.loopback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<AuthCallback, Error>?
    private var timeoutWork: DispatchWorkItem?
    private let lock = NSLock()
    private var settled = false
    /// The browser can reach `/callback` before the caller has entered `waitForCallback`
    /// (the redirect is fast and the listener is already accepting), so a result that
    /// arrives with nobody waiting is held rather than dropped.
    private var pendingResult: Result<AuthCallback, Error>?

    public private(set) var port: UInt16 = 0

    public init(expectedState: String) { self.expectedState = expectedState }

    /// Bind an ephemeral port on 127.0.0.1 and start accepting. Returns the chosen port,
    /// which is what goes into the `/auth/desktop?port=` query.
    @discardableResult
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        let listener: NWListener
        do { listener = try NWListener(using: params) }
        catch { throw LoopbackError.listenerFailed(String(describing: error)) }
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            serveOneRequest(on: connection, queue: self.queue) { head, _, respond in
                self.handle(head: head, respond: respond)
            }
        }

        let once = Once()
        let bound: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { cont.resume(throwing: LoopbackError.listenerFailed(String(describing: error))) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        port = bound
        return bound
    }

    /// Wait for a `/callback` whose `state` matches. Mismatched or code-less requests are
    /// answered and ignored; the wait continues.
    /// Cancelling the calling task ends the wait with `LoopbackError.cancelled` and closes
    /// the port, so a sign-in the user gave up on (lost browser tab, wrong account) can be
    /// abandoned at once instead of after `timeout`.
    public func waitForCallback(timeout: TimeInterval = LoopbackAuthListener.defaultTimeout) async throws -> AuthCallback {
        try await withTaskCancellationHandler {
            try await waitForCallbackUncancellable(timeout: timeout)
        } onCancel: {
            cancel()
        }
    }

    private func waitForCallbackUncancellable(timeout: TimeInterval) async throws -> AuthCallback {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if let pending = pendingResult {
                pendingResult = nil
                lock.unlock()
                cont.resume(with: pending)
                return
            }
            if settled { lock.unlock(); cont.resume(throwing: LoopbackError.cancelled); return }
            continuation = cont
            let work = DispatchWorkItem { [weak self] in self?.settle(.failure(LoopbackError.timedOut)) }
            timeoutWork = work
            lock.unlock()
            queue.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    }

    public func cancel() { settle(.failure(LoopbackError.cancelled)) }

    // MARK: - internals

    private func handle(head: HTTPRequestHead, respond: @escaping (Data) -> Void) {
        guard head.path == "/callback" else {
            respond(HTTPResponseBuilder.response(status: 404))
            return
        }
        guard head.query["state"] == expectedState else {
            // Not our login. Answer it, stay up.
            respond(HTTPResponseBuilder.html(status: 400, Self.page("Sign-in failed",
                "State mismatch — please try signing in again from the app.")))
            return
        }
        guard let code = head.query["code"], !code.isEmpty else {
            respond(HTTPResponseBuilder.html(status: 400, Self.page("Sign-in failed",
                "No authorization code received — please try again from the app.")))
            settle(.failure(IDTAPAPIError.http(400, "no code in callback")))
            return
        }
        let callback = AuthCallback(code: code) { success in
            if success {
                respond(HTTPResponseBuilder.html(status: 200, Self.page("Signed in to IDTAP",
                    "You can close this tab and return to the app.")))
            } else {
                respond(HTTPResponseBuilder.html(status: 502, Self.page("Sign-in failed",
                    "The app could not complete sign-in. Please try again.")))
            }
            self.shutdown()
        }
        settle(.success(callback))
    }

    private func settle(_ result: Result<AuthCallback, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let cont = continuation
        continuation = nil
        if cont == nil { pendingResult = result }
        timeoutWork?.cancel()
        timeoutWork = nil
        lock.unlock()
        // On success the listener stays up until the browser page has been written.
        if case .failure = result { shutdown() }
        switch result {
        case .success(let cb): cont?.resume(returning: cb)
        case .failure(let error): cont?.resume(throwing: error)
        }
    }

    private func shutdown() {
        lock.lock()
        let l = listener
        listener = nil
        lock.unlock()
        l?.cancel()
    }

    static func page(_ title: String, _ body: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(title)</title>
        <style>body{font-family:system-ui;display:grid;place-items:center;height:100vh;margin:0;color:#333}</style>
        <div><h2>\(title)</h2><p>\(body)</p></div>
        """
    }
}
