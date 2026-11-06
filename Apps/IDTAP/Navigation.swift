import Foundation
import IDTAPAPI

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

struct PendingNavigation {
    enum Kind { case push, back, forward }
    let page: Page
    let kind: Kind
}

extension AppModel {
    var currentPage: Page { document.map { .piece($0.summary) } ?? .library }
    var canGoBack: Bool { !backStack.isEmpty && !isNavigating }
    var canGoForward: Bool { !forwardStack.isEmpty && !isNavigating }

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

    /// Runs the navigation now, or parks it behind the unsaved-changes prompt.
    private func request(_ nav: PendingNavigation) async {
        guard !isNavigating else { return }
        if nav.page == currentPage {
            // A history entry for the page already showing: drop it rather than reload.
            switch nav.kind {
            case .push: break
            case .back: backStack.removeLast()
            case .forward: forwardStack.removeLast()
            }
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
    func saveAndContinueNavigation() async {
        guard let nav = pendingNavigation, let doc = document else { return }
        pendingNavigation = nil
        await doc.save()
        if doc.isDirty {
            lastError = "Not saved, so the piece stays open. " + (doc.lastEditMessage ?? "")
            return
        }
        await perform(nav)
    }

    /// Leave without saving; the edits remain as the piece's draft.
    func discardAndContinueNavigation() async {
        guard let nav = pendingNavigation else { return }
        pendingNavigation = nil
        await perform(nav)
    }

    func cancelNavigation() { pendingNavigation = nil }

    private func perform(_ nav: PendingNavigation) async {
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

    private func trimHistory() {
        let limit = 50
        if backStack.count > limit { backStack.removeFirst(backStack.count - limit) }
        if forwardStack.count > limit { forwardStack.removeFirst(forwardStack.count - limit) }
        // Two adjacent library entries add nothing.
        backStack = backStack.enumerated().filter { i, p in i == 0 || !(p == .library && backStack[i - 1] == .library) }.map(\.1)
    }

    // MARK: Recently opened

    private static let recentKey = "studio.swara.idtap.recent"
    private static let recentLimit = 10

    static func loadRecent() -> [TranscriptionSummary] {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let list = try? JSONDecoder().decode([TranscriptionSummary].self, from: data) else { return [] }
        return list
    }

    func noteRecent(_ summary: TranscriptionSummary) {
        recent.removeAll { $0.id == summary.id }
        recent.insert(summary, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        // Local files and the demo do not survive a relaunch as server pieces; keep them for
        // this session only.
        let lasting = recent.filter { !$0.id.hasPrefix("local:") && $0.id != DemoPiece.summary.id }
        if let data = try? JSONEncoder().encode(lasting) { UserDefaults.standard.set(data, forKey: Self.recentKey) }
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }
}
