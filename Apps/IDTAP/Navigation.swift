#if os(macOS)
import AppKit
#else
import Foundation
#endif
import IDTAPAPI

/// Quit again once a window's prompt has been answered (the first attempt was cancelled).
@MainActor private func quitNow() {
    #if os(macOS)
    NSApp.terminate(nil)
    #endif
}

/// Navigation between the app's pages: the transcription library and open pieces.
///
/// Browser-style history: every navigation pushes the page being left onto `backStack`; Back
/// and Forward move between the stacks. Leaving a piece with unsaved edits first asks (the
/// edits are on disk as a draft either way, offered again when the piece is reopened).
enum Page: Equatable {
    case library
    case piece(TranscriptionSummary)

    var title: String {
        switch self {
        case .library: return "Library"
        case .piece(let s): return s.title
        }
    }

    static func == (a: Page, b: Page) -> Bool {
        switch (a, b) {
        case (.library, .library): return true
        case let (.piece(x), .piece(y)): return x.id == y.id
        default: return false
        }
    }
}

/// Something that leaves the open piece and waits on the unsaved-changes prompt: a page
/// navigation, signing out, closing the window, or quitting.
struct PendingNavigation {
    enum Kind { case push, back, forward, signOut, closeWindow, quit }
    var page: Page = .library
    let kind: Kind

    /// The prompt's wording for this action: (title clause, verb for the buttons).
    var verb: String {
        switch kind {
        case .push, .back, .forward: return "Go"
        case .signOut: return "Sign Out"
        case .closeWindow: return "Close"
        case .quit: return "Quit"
        }
    }

    var question: String {
        switch kind {
        case .push, .back, .forward: return "Go to " + (page == .library ? "the library" : "“\(page.title)”") + "?"
        case .signOut: return "Sign out?"
        case .closeWindow: return "Close the window?"
        case .quit: return "Quit IDTAP?"
        }
    }
}

/// One window's state: the piece it shows (or the library), its own Back/Forward history, and
/// its unsaved-changes prompt. Several windows can be open, each with a different piece, like
/// projects in Logic; `AppModel` holds what they share.
@Observable
@MainActor
final class WindowModel: Identifiable {
    let id = UUID()
    let app: AppModel
    var document: DocumentSession?
    var backStack: [Page] = []
    var forwardStack: [Page] = []
    /// A navigation waiting on the unsaved-changes prompt.
    var pendingNavigation: PendingNavigation?
    var isNavigating = false
    /// Errors from this window's own actions (a piece failing to open, a failed save).
    var lastError: String?
    /// The New Transcription sheet is up (File ▸ New Transcription…, or the library's button).
    var showNewTranscription = false
    /// The sheet comes up with this recording chosen (the Recordings library's New Transcription).
    var newTranscriptionRecording: NewTranscriptionRecording?
    /// The sheet comes up for File ▸ Transcribe Recording…: model box ticked, file panel open.
    var newTranscriptionWithModel = false
    /// File ▸ Move to Trash… / Delete… on the open piece is asking for confirmation.
    var confirmDeleteOpenPiece = false
    #if os(macOS)
    /// The AppKit window, set when the view lands in it.
    @ObservationIgnored weak var nsWindow: NSWindow?
    @ObservationIgnored var closeGuard: WindowCloseGuard?
    #endif

    init(app: AppModel) { self.app = app }

    var currentPage: Page { document.map { .piece($0.summary) } ?? .library }
    var canGoBack: Bool { !backStack.isEmpty && !isNavigating }
    var canGoForward: Bool { !forwardStack.isEmpty && !isNavigating }

    /// Open a piece in this window (history and recents are recorded). If another window
    /// already shows it, that window comes forward instead.
    func open(_ summary: TranscriptionSummary) async { await navigate(to: .piece(summary)) }
    func navigate(to page: Page) async { await request(PendingNavigation(page: page, kind: .push)) }
    func showLibrary() async { await navigate(to: .library) }

    func goBack() async {
        guard let page = backStack.last else { return }
        await request(PendingNavigation(page: page, kind: .back))
    }

    func goForward() async {
        guard let page = forwardStack.last else { return }
        await request(PendingNavigation(page: page, kind: .forward))
    }

    /// Sign out (every window), asking first wherever there are unsaved edits.
    func requestSignOut() async { await app.requestSignOut(from: self) }

    func bringToFront() {
        #if os(macOS)
        nsWindow?.makeKeyAndOrderFront(nil)
        #endif
    }

    /// What File ▸ Move to Trash… / Delete… would do to the open piece: trash its file on this
    /// Mac, or delete it from swara.studio (owner only); nil when neither applies.
    var deleteOpenPieceVerb: String? {
        guard let s = document?.summary, !DemoPiece.isDemo(s.id) else { return nil }
        if app.local.items.contains(where: { $0.id == s.id }) { return "Move to Trash" }
        return app.isOwner(s) ? "Delete" : nil
    }

    /// Delete the piece this window shows, from its open state: close it here (unsaved edits
    /// go with it), drop it from this window's history, remove it, and show the library.
    func deleteOpenPiece() async {
        guard deleteOpenPieceVerb != nil, let s = document?.summary else { return }
        let item = app.local.items.first { $0.id == s.id }
        closeDocument()
        if let item { app.trashLocal(item) } else { await app.delete(s) }
    }

    /// A piece that is gone leaves this window's Back/Forward history, so Back never lands on
    /// it (or on an unrelated file that later takes its name).
    func forgetPiece(id: String) {
        let isThis: (Page) -> Bool = { if case .piece(let p) = $0 { return p.id == id }; return false }
        backStack.removeAll(where: isThis)
        forwardStack.removeAll(where: isThis)
    }

    /// Back to the library with no history (after signing out).
    func resetToLibrary() {
        closeDocument()
        backStack = []
        forwardStack = []
        pendingNavigation = nil
    }

    /// Window close and quit are asked by AppKit, which wants a yes or no now. True means go
    /// ahead (nothing unsaved; on close the piece is closed first). False refuses this attempt
    /// and shows the prompt; choosing to leave closes the window, or quits again (the app
    /// delegate then moves on to the next window with unsaved edits).
    func shouldLeave(for kind: PendingNavigation.Kind) -> Bool {
        if pendingNavigation != nil { return false }
        if document?.isDirty == true {
            pendingNavigation = PendingNavigation(kind: kind)
            return false
        }
        if kind == .closeWindow { closeDocument() }
        return true
    }

    /// Runs the navigation now, or parks it behind the unsaved-changes prompt.
    private func request(_ nav: PendingNavigation) async {
        guard !isNavigating else { return }
        if nav.page == currentPage {
            // A history entry for the page already showing: drop it rather than reload.
            switch nav.kind {
            case .back: backStack.removeLast()
            case .forward: forwardStack.removeLast()
            default: break
            }
            return
        }
        // One window per piece: if another window shows it, bring that one forward.
        if case .piece(let s) = nav.page, let other = app.window(showing: s.id), other !== self {
            other.bringToFront()
            return
        }
        if document?.isDirty == true {
            pendingNavigation = nav
            return
        }
        await perform(nav)
    }

    // MARK: The unsaved-changes prompt (RootView shows it while `pendingNavigation` is set)

    /// Save, then leave. Stays put if the save did not go through (its message shows in the
    /// editor's mode row).
    ///
    /// The prompt's buttons pass the navigation they were shown for: SwiftUI dismisses the
    /// prompt (which clears `pendingNavigation`) before the button's task runs.
    func saveAndContinueNavigation(_ shown: PendingNavigation? = nil) async {
        guard let nav = shown ?? pendingNavigation, let doc = document else { return }
        pendingNavigation = nil
        await doc.save()
        if doc.isDirty {
            lastError = "Not saved, so the piece stays open. " + (doc.lastEditMessage ?? "")
            return
        }
        await perform(nav)
    }

    /// Leave without saving; the edits remain as the piece's draft.
    func discardAndContinueNavigation(_ shown: PendingNavigation? = nil) async {
        guard let nav = shown ?? pendingNavigation else { return }
        pendingNavigation = nil
        await perform(nav)
    }

    func cancelNavigation() {
        pendingNavigation = nil
    }

    private func perform(_ nav: PendingNavigation) async {
        switch nav.kind {
        case .signOut:
            // This window is settled; ask the next one with unsaved edits, or sign out.
            closeDocument()
            await app.requestSignOut(from: nil)
            return
        case .closeWindow:
            closeDocument()
            #if os(macOS)
            await waitForPromptToClose()
            closeGuard?.closeNow()
            #endif
            return
        case .quit:
            // This window is settled; quitting again asks the next one, or quits.
            closeDocument()
            await waitForPromptToClose()
            quitNow()
            return
        case .push, .back, .forward:
            break
        }
        isNavigating = true
        defer { isNavigating = false }
        let from = currentPage
        let savedBack = backStack, savedForward = forwardStack
        switch nav.kind {
        case .push:
            backStack.append(from)
            forwardStack.removeAll()
        case .back:
            backStack.removeLast()
            forwardStack.append(from)
        case .forward:
            forwardStack.removeLast()
            backStack.append(from)
        default:
            break
        }
        closeDocument()
        if case .piece(let summary) = nav.page, !(await loadDocument(summary)) {
            // The piece failed to open (the error is shown), so we are on the library.
            backStack = savedBack
            forwardStack = savedForward
            if from != .library { backStack.append(from) }
        }
        trimHistory()
    }

    /// Load a piece into this window without touching history. False if it failed to load.
    func loadDocument(_ summary: TranscriptionSummary) async -> Bool {
        let session = DocumentSession(summary: summary, client: app.client, pieces: app.pieces)
        document = session
        await session.load()
        if let err = session.loadError {
            lastError = err
            document = nil
            return false
        }
        app.noteRecent(summary)
        return true
    }

    func closeDocument() {
        document?.close()
        document = nil
    }

    /// AppKit refuses to close a window, or to quit, while a sheet is attached; the prompt is
    /// one, and it is still going away when its answer runs. Wait for it (at most a second).
    private func waitForPromptToClose() async {
        #if os(macOS)
        for _ in 0..<40 {
            if nsWindow?.attachedSheet == nil { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #endif
    }

    private func trimHistory() {
        let limit = 50
        if backStack.count > limit { backStack.removeFirst(backStack.count - limit) }
        if forwardStack.count > limit { forwardStack.removeFirst(forwardStack.count - limit) }
        // Two adjacent library entries add nothing.
        backStack = backStack.enumerated().filter { i, p in i == 0 || !(p == .library && backStack[i - 1] == .library) }.map(\.1)
    }
}

/// What a window opens with: the library, or a piece by id. The token keeps every new window
/// distinct, so SwiftUI never reuses a window that has since moved on to another page.
enum WindowContent: Codable, Hashable {
    case library(token: UUID)
    case piece(id: String, token: UUID)
}

/// A recording handed to the New Transcription sheet: a file on this Mac, or one on swara.studio.
enum NewTranscriptionRecording {
    case file(URL)
    case server(RecordingSummary)
}
