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

    // Navigation between the library and pieces (see Navigation.swift).
    var backStack: [Page] = []
    var forwardStack: [Page] = []
    var recent: [TranscriptionSummary] = AppModel.loadRecent()
    /// A navigation waiting on the unsaved-changes prompt.
    var pendingNavigation: PendingNavigation?
    var isNavigating = false
    /// Set once the unsaved-changes prompt has approved quitting.
    var quitApproved = false

    init(client: IDTAPClientProtocol = AppModel.defaultClient(),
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
        closeDocument()
        backStack = []
        forwardStack = []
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

    /// Open a piece as a new page (history and recents are recorded). See Navigation.swift.
    func open(_ summary: TranscriptionSummary) async {
        await navigate(to: .piece(summary))
    }

    /// Load a piece into the editor without touching history. False if it failed to load.
    func loadDocument(_ summary: TranscriptionSummary) async -> Bool {
        let session = DocumentSession(summary: summary, client: client, pieces: pieces)
        document = session
        await session.load()
        if let err = session.loadError {
            lastError = err
            document = nil
            return false
        }
        noteRecent(summary)
        return true
    }

    // MARK: Library management (owner/editor rules mirror the server; see IDTAPAPI HANDOFF)

    var editableCollections: [CollectionSummary] = []
    private var realClient: IDTAPClient? { (client as? DemoAwareClient)?.inner as? IDTAPClient }

    func isOwner(_ s: TranscriptionSummary) -> Bool { user != nil && s.userID == user?.uid }

    func loadEditableCollections() async {
        guard let real = realClient else { return }
        editableCollections = (try? await real.editableCollections()) ?? []
    }

    func clone(_ s: TranscriptionSummary, title: String) async {
        guard let real = realClient else { return }
        do {
            let newID = try await real.cloneTranscription(id: s.id, title: title)
            await refreshLibrary()
            if let made = library.first(where: { $0.id == newID }) { await open(made) }
        } catch { lastError = "Clone failed: \(error)" }
    }

    func rename(_ s: TranscriptionSummary, title: String) async {
        guard let real = realClient else { return }
        do { _ = try await real.updateTranscriptionTitle(id: s.id, title: title); await refreshLibrary() }
        catch { lastError = "Rename failed: \(error)" }
    }

    func setPublicView(_ s: TranscriptionSummary, _ publicView: Bool) async {
        guard let real = realClient else { return }
        do {
            _ = try await real.updateTranscriptionVisibility(id: s.id, permissions: publicView ? .publiclyViewable : .private)
            await refreshLibrary()
        } catch { lastError = "Visibility change failed: \(error)" }
    }

    func delete(_ s: TranscriptionSummary) async {
        guard let real = realClient else { return }
        do { _ = try await real.deleteTranscription(id: s.id); await refreshLibrary() }
        catch { lastError = "Delete failed: \(error)" }
    }

    func add(_ s: TranscriptionSummary, toCollection c: CollectionSummary) async {
        guard let real = realClient else { return }
        do { _ = try await real.addTranscription(s.id, toCollection: c.id) }
        catch { lastError = "Add to collection failed: \(error)" }
    }

    func closeDocument() {
        document?.close()
        document = nil
    }
}

extension AppModel {
    /// The real client. `IDTAP_NO_KEYCHAIN=1` keeps the session in memory, so a scripted run
    /// never stops at a keychain access prompt.
    nonisolated static func defaultClient() -> IDTAPClientProtocol {
        ProcessInfo.processInfo.environment["IDTAP_NO_KEYCHAIN"] != nil
            ? IDTAPClient(tokenStore: MemoryTokenStore()) : IDTAPClient()
    }
}
