import Foundation
import Observation
import IDTAPAPI

/// App-wide state: the API client, session, library, and the open document.
@Observable
@MainActor
final class AppModel {
    let client: IDTAPClientProtocol
    let pieces: PieceProvider

    var user: SessionUser?
    var library: [TranscriptionSummary] = []
    var libraryFilter = ""
    var isLoadingLibrary = false
    var isSigningIn = false
    var document: DocumentSession?
    var lastError: String?

    init(client: IDTAPClientProtocol = IDTAPClient(),
         pieces: PieceProvider = DefaultPieceProvider()) {
        self.client = DemoAwareClient(inner: client)
        self.pieces = DemoAwarePieceProvider(inner: pieces)
        self.user = client.currentUser
    }

    /// Validate a stored token at launch so a stale session never shows a stale library.
    func restoreSession() async {
        if let real = (client as? DemoAwareClient)?.inner as? IDTAPClient {
            user = await real.restoreSession()
        } else {
            user = client.currentUser
        }
        if user != nil { await refreshLibrary() }
    }

    var filteredLibrary: [TranscriptionSummary] {
        let q = libraryFilter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return library }
        return library.filter {
            $0.title.lowercased().contains(q)
                || ($0.ragaName ?? "").lowercased().contains(q)
                || $0.instrumentation.joined(separator: " ").lowercased().contains(q)
        }
    }

    func signIn() async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            user = try await client.signIn()
            await refreshLibrary()
        } catch {
            lastError = "Sign-in failed: \(error)"
        }
    }

    func signOut() async {
        await client.signOut()
        user = nil
        library = []
        document = nil
    }

    var libraryFromCache = false

    func refreshLibrary() async {
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        do {
            if let real = (client as? DemoAwareClient)?.inner as? IDTAPClient {
                // Falls back to the on-device copy only on transport failure (offline iPad).
                library = try await real.transcriptionsAllowingCache()
                libraryFromCache = real.cachedTranscriptions().map { $0 == library } ?? false
            } else {
                library = try await client.transcriptions()
            }
        } catch {
            lastError = "Could not load transcriptions: \(error)"
        }
    }

    func open(_ summary: TranscriptionSummary) async {
        let session = DocumentSession(summary: summary, client: client, pieces: pieces)
        document = session
        await session.load()
        if let err = session.loadError {
            lastError = err
            document = nil
        }
    }

    func closeDocument() {
        document?.close()
        document = nil
    }
}
