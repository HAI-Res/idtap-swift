import Foundation
import Observation
import IDTAPAPI

/// The two halves of the library: transcriptions on swara.studio, and files on this Mac.
enum LibrarySource: String, CaseIterable, Identifiable {
    case online, local
    var id: String { rawValue }
}

/// What the library window lists: transcriptions, or the recordings they are made from (#21).
enum LibraryKind: String, CaseIterable, Identifiable {
    case transcriptions, recordings
    var id: String { rawValue }
}

/// App-wide state shared by every window: the API client, the session, the library, recently
/// opened pieces, and the open windows. Each window's own piece and history live in its
/// `WindowModel` (WindowModel.swift).
@Observable
@MainActor
final class AppModel {
    let client: IDTAPClientProtocol
    let pieces: PieceProvider

    var user: SessionUser?
    var library: [TranscriptionSummary] = []
    var isLoadingLibrary = false
    var isSigningIn = false
    /// Errors from library operations (sign-in, refresh, rename…); the active window shows them.
    var lastError: String?
    var recent: [TranscriptionSummary] = AppModel.loadRecent()
    /// Transcription files on this Mac ("On this Mac" in the library).
    let local = LocalLibrary()
    /// Which part of the library the library windows show.
    var librarySource: LibrarySource = .online
    /// Transcriptions or recordings (Go ▸ Transcription Library / Recording Library).
    var libraryKind: LibraryKind = .transcriptions
    /// The recordings on swara.studio this account can open, as last loaded (the Recordings library).
    var serverRecordings: [RecordingSummary] = []
    var isLoadingRecordings = false
    var recordingsError: String?

    /// Every open window, in the order they opened.
    private(set) var windows: [WindowModel] = []
    /// Summaries handed to a window that is about to open (`openWindow(value:)` carries only an id).
    var summariesForNewWindows: [String: TranscriptionSummary] = [:]

    init(client: IDTAPClientProtocol = AppModel.defaultClient(),
         pieces: PieceProvider = DefaultPieceProvider()) {
        self.client = DemoAwareClient(inner: client)
        self.pieces = DemoAwarePieceProvider(inner: pieces)
        self.user = client.currentUser
    }

    // MARK: Windows

    func register(_ window: WindowModel) {
        if !windows.contains(where: { $0 === window }) { windows.append(window) }
    }

    func unregister(_ window: WindowModel) {
        windows.removeAll { $0 === window }
    }

    /// The window showing this piece, if any: a piece is open in at most one window, so two
    /// copies of its edits can never overwrite each other.
    func window(showing id: String) -> WindowModel? {
        windows.first { $0.document?.summary.id == id }
    }

    /// Find a summary for a piece id: one handed over for a new window, a recent piece, or the
    /// library (in that order).
    func summary(for id: String) -> TranscriptionSummary? {
        if let s = summariesForNewWindows[id] { return s }
        if let s = recent.first(where: { $0.id == id }) { return s }
        if id == DemoPiece.summary.id { return DemoPiece.summary }
        if id == DemoPiece.second.id { return DemoPiece.second }
        return library.first { $0.id == id }
    }

    // MARK: Session and library

    /// Validate a stored token at launch so a stale session never shows a stale library.
    func restoreSession() async {
        if let real = (client as? DemoAwareClient)?.inner as? IDTAPClient {
            user = await real.restoreSession()
        } else {
            user = client.currentUser
        }
        if user != nil { await refreshLibrary() }
    }

    /// The sign-in under way, so Cancel can stop it. While it runs the app is waiting for
    /// the browser to come back, which can take up to five minutes if the tab got lost.
    private var signInTask: Task<Void, Never>?

    func signIn() async {
        if let running = signInTask { await running.value; return }
        let task = Task { await runSignIn() }
        signInTask = task
        await task.value
    }

    /// Stop waiting for the browser. The sign-in page may stay open; finishing it later
    /// does nothing, and Sign in starts a fresh attempt.
    func cancelSignIn() {
        signInTask?.cancel()
    }

    private func runSignIn() async {
        isSigningIn = true
        defer { isSigningIn = false; signInTask = nil }
        do {
            let signedIn = try await client.signIn()
            try Task.checkCancellation()
            user = signedIn
            await refreshLibrary()
        } catch {
            // The user pressed Cancel: that is not a failure to report.
            if Task.isCancelled || error is CancellationError { return }
            if case LoopbackError.cancelled = error { return }
            if case WebAuthError.cancelledByUser = error { return }
            lastError = "Sign-in failed: \(error)"
        }
    }

    /// Sign out, asking first in each window that has unsaved edits (one at a time; each
    /// answer comes back here until none is left).
    func requestSignOut(from requester: WindowModel? = nil) async {
        let dirty = windows.filter { $0.document?.isDirty == true }
        if let w = dirty.first(where: { $0 === requester }) ?? dirty.first {
            w.pendingNavigation = PendingNavigation(kind: .signOut)
            w.bringToFront()
            return
        }
        await signOut()
    }

    /// Sign out now: every window closes its piece and goes back to the library.
    func signOut() async {
        await client.signOut()
        user = nil
        library = []
        for w in windows { w.resetToLibrary() }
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

    // MARK: Library management (owner/editor rules mirror the server; see IDTAPAPI HANDOFF)

    var editableCollections: [CollectionSummary] = []
    private var realClient: IDTAPClient? { (client as? DemoAwareClient)?.inner as? IDTAPClient }
    /// The signed-in connection to swara.studio, for the model downloads (ModelInstaller).
    var modelTransport: Transport? { realClient?.transport ?? (client as? IDTAPClient)?.transport }

    func isOwner(_ s: TranscriptionSummary) -> Bool { user != nil && s.userID == user?.uid }

    // MARK: Recordings on swara.studio

    /// The recordings on swara.studio this account can open (`canView`), for New Transcription's
    /// "From swara.studio…". Newest-looking first is not knowable from the metadata, so by title.
    func viewableRecordings() async throws -> [RecordingSummary] {
        guard let real = realClient else { throw CocoaError(.featureUnsupported) }
        return try await real.audioRecordings().filter(\.canView)
            .sorted {
                $0.title.trimmingCharacters(in: .whitespaces)
                    .localizedCaseInsensitiveCompare($1.title.trimmingCharacters(in: .whitespaces)) == .orderedAscending
            }
    }

    /// Load (or reload) `serverRecordings` for the Recordings library.
    func refreshRecordings() async {
        guard user != nil else { serverRecordings = []; return }
        isLoadingRecordings = true
        defer { isLoadingRecordings = false }
        do { serverRecordings = try await viewableRecordings(); recordingsError = nil }
        catch { recordingsError = "Could not load the recordings: \(error.localizedDescription)" }
    }

    /// The transcriptions on swara.studio made from one recording (that this account can see).
    func transcriptions(ofRecording audioID: String) async throws -> [TranscriptionSummary] {
        guard let real = realClient else { throw CocoaError(.featureUnsupported) }
        return try await real.transcriptionsOfRecording(audioID: audioID)
    }

    /// The audio of a swara.studio recording, downloaded into the media cache (once).
    func recordingAudio(id: String, progress: ((Double) -> Void)? = nil) async throws -> URL {
        try await client.media(audioID: id, progress: progress).audioURL
    }

    func loadEditableCollections() async {
        guard let real = realClient else { return }
        editableCollections = (try? await real.editableCollections()) ?? []
    }

    /// Clone a piece; returns the copy (the caller opens it in its window).
    func clone(_ s: TranscriptionSummary, title: String) async -> TranscriptionSummary? {
        guard let real = realClient else { return nil }
        do {
            let newID = try await real.cloneTranscription(id: s.id, title: title)
            await refreshLibrary()
            return library.first(where: { $0.id == newID })
        } catch { lastError = "Clone failed: \(error)"; return nil }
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

    /// Delete an online piece. Refused while a window has it open (delete it from that window
    /// instead, which closes it first).
    func delete(_ s: TranscriptionSummary) async {
        guard let real = realClient else { return }
        if window(showing: s.id) != nil { lastError = Self.openElsewhere(s.title); return }
        do {
            _ = try await real.deleteTranscription(id: s.id)
            DocumentSession.discardDraft(forID: s.id)
            forgetRecent(s.id)
            windows.forEach { $0.forgetPiece(id: s.id) }
            await refreshLibrary()
        } catch { lastError = "Delete failed: \(error)" }
    }

    /// Move a file on this Mac to the Trash. Refused while a window has it open (its edits
    /// could then never be saved); delete it from that window instead. Every window's library
    /// shares `local`, so the row goes from all of them at once.
    @discardableResult
    func trashLocal(_ item: LocalLibrary.Item) -> Bool {
        if window(showing: item.id) != nil { lastError = Self.openElsewhere(item.summary.title); return false }
        do { try local.moveToTrash(item) } catch {
            lastError = "Could not move it to the Trash: \(error.localizedDescription)"
            return false
        }
        forgetRecent(item.id)
        windows.forEach { $0.forgetPiece(id: item.id) }
        return true
    }

    static func openElsewhere(_ title: String) -> String {
        "“\(title)” is open in a window. Close it first, or delete it from that window (File ▸ Move to Trash… or Delete…)."
    }

    func add(_ s: TranscriptionSummary, toCollection c: CollectionSummary) async {
        guard let real = realClient else { return }
        do { _ = try await real.addTranscription(s.id, toCollection: c.id) }
        catch { lastError = "Add to collection failed: \(error)" }
    }

    // MARK: Local transcriptions

    /// Raga names for the new-transcription sheet (from swara.studio; empty when offline).
    func ragaNames() async -> [String] {
        guard let real = realClient else { return [] }
        return ((try? await real.ragaNames()) ?? []).sorted()
    }

    /// Upload a local transcription to swara.studio as a new private transcription owned by
    /// the signed-in user. Returns the new transcription's summary (the caller may open it).
    func upload(_ item: LocalLibrary.Item) async -> TranscriptionSummary? {
        guard user != nil, let real = realClient else {
            lastError = "Sign in to upload “\(item.summary.title)” to swara.studio."
            return nil
        }
        guard let data = try? Data(contentsOf: item.url), let body = LocalLibrary.uploadBody(from: data) else {
            lastError = "“\(item.summary.title)” could not be read as a transcription."
            return nil
        }
        do {
            let newID = try await real.insertNewTranscription(pieceJSON: body)
            local.markUploaded(item, as: newID)
            await refreshLibrary()
            return library.first { $0.id == newID }
        } catch {
            lastError = "Upload of “\(item.summary.title)” failed: \(error)"
            return nil
        }
    }

    // MARK: Recently opened

    private static let recentKey = "studio.swara.idtap.recent"
    private static let recentLimit = 10

    static func loadRecent() -> [TranscriptionSummary] {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let list = try? JSONDecoder().decode([TranscriptionSummary].self, from: data) else { return [] }
        return list
    }

    /// A piece that is gone (deleted, or its file trashed) leaves the recent list.
    func forgetRecent(_ id: String) {
        guard recent.contains(where: { $0.id == id }) else { return }
        recent.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: Self.recentKey) }
    }

    func noteRecent(_ summary: TranscriptionSummary) {
        recent.removeAll { $0.id == summary.id }
        recent.insert(summary, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        // Local files and the demo do not survive a relaunch as server pieces; keep them for
        // this session only.
        // Files in the local library are kept (they are still there after a relaunch).
        let lasting = recent.filter {
            (!$0.id.hasPrefix("local:") || LocalLibrary.url(forID: $0.id) != nil) && !DemoPiece.isDemo($0.id)
        }
        if let data = try? JSONEncoder().encode(lasting) { UserDefaults.standard.set(data, forKey: Self.recentKey) }
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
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
