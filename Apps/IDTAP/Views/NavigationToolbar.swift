import SwiftUI
import IDTAPAPI

/// Window toolbar on every page: Back / Forward (browser-style history), Library, and a
/// Recent menu. The Go menu in the menu bar has the same commands with shortcuts.
struct NavigationToolbar: ToolbarContent {
    @Environment(WindowModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { Task { await model.goBack() } } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!model.canGoBack)
                .help(model.backStack.last.map { "Back to \($0.title) (⌘[)" } ?? "Back (⌘[)")
            Button { Task { await model.goForward() } } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!model.canGoForward)
                .help(model.forwardStack.last.map { "Forward to \($0.title) (⌘])" } ?? "Forward (⌘])")
            Button { Task { await model.showLibrary() } } label: { Label("Library", systemImage: "books.vertical") }
                .labelStyle(.titleAndIcon)
                .disabled(model.currentPage == .library || model.isNavigating)
                .help("Back to the transcription library (⇧⌘L)")
            RecentMenu()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.document != nil { InspectorToggle() }
            InstructionsToggle()
            SettingsButton()
        }
    }
}

/// The recently opened pieces, newest first; used by the toolbar and the Go menu.
struct RecentMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var model

    var body: some View {
        Menu {
            RecentItems(window: model)
        } label: {
            Label("Recent", systemImage: "clock")
        }
        .disabled(app.recent.isEmpty || model.isNavigating)
        .help("Recently opened transcriptions")
    }
}

struct RecentItems: View {
    @Environment(AppModel.self) private var app
    /// The window the menu acts in (nil from the menu bar with no window in front).
    var window: WindowModel?

    var body: some View {
        if app.recent.isEmpty {
            Text("No recent transcriptions")
        } else {
            ForEach(app.recent) { s in
                let current = window?.currentPage == .piece(s)
                Button {
                    Task { await window?.open(s) }
                } label: {
                    if current { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
                .disabled(current)
            }
            Divider()
            Button("Clear Recent") { app.clearRecent() }
        }
    }
}
