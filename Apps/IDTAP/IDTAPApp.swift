import IDTAPAPI
import SwiftUI
import AVFoundation
import IDTAPAudio
import IDTAPCore
import IDTAPCanvas

// IDTAP — native shell. Motion policy: nothing translates smoothly. The root disables SwiftUI's
// implicit animations for the whole tree; views that need a fade opt in explicitly with an
// opacity-only transaction.

@main
struct IDTAPApp: App {
    #if os(macOS)
    // The delegate owns the model, so quitting can ask about unsaved edits (WindowLifecycle).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private var model: AppModel { appDelegate.model }
    #else
    @State private var model = AppModel()
    #endif

    var body: some Scene {
        // One window per open piece (or the library), like projects in Logic. The default
        // window at launch has no value and shows the library.
        WindowGroup("IDTAP", for: WindowContent.self) { $content in
            WindowRoot(app: model, content: content)
                .transaction { $0.animation = nil }
                .frame(minWidth: 1180, minHeight: 720)
        }
        #if os(macOS)
        .windowStyle(.titleBar)
        .commands { EditorCommands(app: model) }
        #endif

        #if os(macOS)
        // The app's Settings window (⌘,); the toolbar gear shows the same view in a popover.
        Settings { SettingsView().padding(.vertical, 8) }
        #endif
    }
}

/// The menu bar's commands. They act on the window in front (its piece, its history).
struct EditorCommands: Commands {
    let app: AppModel
    @FocusedValue(\.windowModel) private var window
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Inspector.storageKey) private var inspectorShown = true
    private var document: DocumentSession? { window?.document }

    var body: some Commands {
        // What the web-style nav strip used to hold: the web app and the account. Moving
        // between pages is in the Go menu.
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(value: WindowContent.library(token: UUID())) }
                .keyboardShortcut("n", modifiers: [.command])
            Button("New Transcription…") {
                // In the window in front (back to its library first), or a new window.
                if let window {
                    Task { await window.showLibrary(); window.showNewTranscription = true }
                } else {
                    openWindow(value: WindowContent.library(token: UUID()))
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Transcribe Recording…") {
                // The New Transcription sheet with the model box ticked (docs/model-integration.md).
                if let window {
                    Task { await window.showLibrary(); window.newTranscriptionWithModel = true; window.showNewTranscription = true }
                } else {
                    openWindow(value: WindowContent.library(token: UUID()))
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .option, .shift])
            Button("Add Recording…") {
                guard let doc = document, let url = RecordingPicker.choose() else { return }
                Task { await doc.addRecording(from: url) }
            }
            .disabled(document?.localFileURL == nil || document?.recordingFileName != nil)
            Button("Import Transcription…") {
                // Into "On this Mac"; the window in front shows it (a new window if none).
                guard let urls = LibraryImport.chooseFiles() else { return }
                let result = app.local.importFiles(urls)
                app.librarySource = .local
                if !result.errors.isEmpty { app.lastError = "Not imported:\n" + result.errors.joined(separator: "\n") }
                if let window { Task { await window.showLibrary() } }
                else { openWindow(value: WindowContent.library(token: UUID())) }
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Button("Open in swara.studio") {
                let id = document?.summary.id
                let path = id.map { "editor?id=\($0)&t=\(Int(document?.playheadTime ?? 0))" } ?? ""
                if let url = URL(string: "https://swara.studio/" + path) { NSWorkspace.shared.open(url) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            if let user = app.user {
                Text("Signed in as \(user.name ?? user.email ?? "unknown")")
                Button("Sign Out") { Task { await app.requestSignOut(from: window) } }
            } else {
                Button("Sign In…") { Task { await app.signIn() } }
            }
        }
        CommandGroup(after: .toolbar) {
            Toggle("Show Inspector", isOn: $inspectorShown)
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        CommandMenu("Go") {
            Button(window?.backStack.last.map { "Back to \($0.title)" } ?? "Back") { Task { await window?.goBack() } }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(!(window?.canGoBack ?? false))
            Button(window?.forwardStack.last.map { "Forward to \($0.title)" } ?? "Forward") { Task { await window?.goForward() } }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(!(window?.canGoForward ?? false))
            Divider()
            Button("Transcription Library") { Task { await window?.showLibrary() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(window == nil || window?.currentPage == .library || window?.isNavigating == true)
            Menu("Recent Transcriptions") { RecentItems(window: window).environment(app) }
                .disabled(app.recent.isEmpty)
        }
        CommandMenu("Mode") {
            ForEach(Array(ModeRow.modes.enumerated()), id: \.offset) { i, info in
                Button(info.name) { document?.editMode = info.mode }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [.command])
                    .disabled(document == nil)
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { Task { await document?.save() } }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(!(document?.canSave ?? false))
            Divider()
            Button((window?.deleteOpenPieceVerb ?? "Move to Trash") + "…") { window?.confirmDeleteOpenPiece = true }
                .disabled(window?.deleteOpenPieceVerb == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(document?.undoTitle ?? "Undo") { TextFocus.route(text: { $0.undoManager?.undo() }) { document?.undo() } }
                .keyboardShortcut("z", modifiers: [.command])
            Button(document?.redoTitle ?? "Redo") { TextFocus.route(text: { $0.undoManager?.redo() }) { document?.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Button("Edit History…") { document?.showHistory = true }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(document?.isEditable != true)
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { TextFocus.route(text: { $0.cut(nil) }) {  } }
                .keyboardShortcut("x", modifiers: [.command])
            Button("Copy") { TextFocus.route(text: { $0.copy(nil) }) { document?.copySelection() } }
                .keyboardShortcut("c", modifiers: [.command])
            Button("Paste at Playhead") { TextFocus.route(text: { $0.paste(nil) }) { document?.pasteAtPlayhead() } }
                .keyboardShortcut("v", modifiers: [.command])
            Button("Select All") { TextFocus.route(text: { $0.selectAll(nil) }) {} }
                .keyboardShortcut("a", modifiers: [.command])
        }
        CommandMenu("Edit Transcription") {
            Button("Commit Drawn Points") { TextFocus.route(text: { $0.insertNewline(nil) }) { document?.commitPendingPoints() } }
                .keyboardShortcut(.return, modifiers: [])
                .disabled((document?.pendingPoints.count ?? 0) < 2)
            Divider()
            Button("Delete Selected") { TextFocus.route(text: { $0.deleteBackward(nil) }) { document?.deleteSelection() } }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(document?.selection.isEmpty ?? true)
            Divider()
            Button("Insert Silence Left") { document?.insertSilent(left: true) }
            Button("Insert Silence Right") { document?.insertSilent(left: false) }
            Button("Insert Fixed Left") { document?.insertFixed(left: true) }
            Button("Insert Fixed Right") { document?.insertFixed(left: false) }
            Divider()
            Button("Slope Up (⌥→ / ⌥↑ with a trajectory)") { document?.nudgeSelectedSlope(up: true) }
            Button("Slope Down (⌥← / ⌥↓ with a trajectory)") { document?.nudgeSelectedSlope(up: false) }
            Divider()
            Button("Next Trajectory / Phrase") { TextFocus.route(text: { $0.insertTab(nil) }) { document?.tabKey(backwards: false) } }
                .keyboardShortcut(.tab, modifiers: [])
                .disabled(document == nil)
            Button("Previous Trajectory / Phrase") { TextFocus.route(text: { $0.insertBacktab(nil) }) { document?.tabKey(backwards: true) } }
                .keyboardShortcut(.tab, modifiers: [.shift])
                .disabled(document == nil)
            Divider()
            Button("Escape: Clear Selection, Back to Select") { TextFocus.route(text: { $0.cancelOperation(nil) }) { document?.escapeKey() } }
                .keyboardShortcut(.escape, modifiers: [])
        }
        CommandMenu("Transport") {
            Button(document?.isPlaying == true ? "Pause" : "Play") { TextFocus.route(text: { TextFocus.type(" ", into: $0) }) { document?.togglePlay() } }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(document == nil)
            Button("Back 15 s") { TextFocus.route(text: { $0.moveToLeftEndOfLine(nil) }) { document?.nudge(by: -15) } }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(document == nil)
            Button("Forward 15 s") { TextFocus.route(text: { $0.moveToRightEndOfLine(nil) }) { document?.nudge(by: 15) } }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(document == nil)
            Button("Previous Phrase") { TextFocus.route(text: { $0.moveToBeginningOfDocument(nil) }) { document?.goToPreviousPhrase() } }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(document == nil)
            Button("Next Phrase") { TextFocus.route(text: { $0.moveToEndOfDocument(nil) }) { document?.goToNextPhrase() } }
                .keyboardShortcut(.downArrow, modifiers: [.command])
                .disabled(document == nil)
            Divider()
            Button("Left (scroll · nudge dot · ⌥ slope)") { TextFocus.route(text: { $0.moveLeft(nil) }) { document?.arrowKey(.left) } }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(document == nil)
            Button("Right (scroll · nudge dot · ⌥ slope)") { TextFocus.route(text: { $0.moveRight(nil) }) { document?.arrowKey(.right) } }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(document == nil)
            Button("Up (scroll · nudge dot · ⌥ slope)") { TextFocus.route(text: { $0.moveUp(nil) }) { document?.arrowKey(.up) } }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(document == nil)
            Button("Down (scroll · nudge dot · ⌥ slope)") { TextFocus.route(text: { $0.moveDown(nil) }) { document?.arrowKey(.down) } }
                .keyboardShortcut(.downArrow, modifiers: [])
                .disabled(document == nil)
            Button("⌥ Left: nudge ×5 / slope down") { TextFocus.route(text: { $0.moveWordLeft(nil) }) { document?.arrowKey(.left, alted: true) } }
                .keyboardShortcut(.leftArrow, modifiers: [.option])
            Button("⌥ Right: nudge ×5 / slope up") { TextFocus.route(text: { $0.moveWordRight(nil) }) { document?.arrowKey(.right, alted: true) } }
                .keyboardShortcut(.rightArrow, modifiers: [.option])
            Button("⌥ Up: nudge ×5 / slope up") { TextFocus.route(text: { $0.moveToBeginningOfParagraph(nil) }) { document?.arrowKey(.up, alted: true) } }
                .keyboardShortcut(.upArrow, modifiers: [.option])
            Button("⌥ Down: nudge ×5 / slope down") { TextFocus.route(text: { $0.moveToEndOfParagraph(nil) }) { document?.arrowKey(.down, alted: true) } }
                .keyboardShortcut(.downArrow, modifiers: [.option])
            Button("Select Previous Dot") { TextFocus.route(text: { $0.moveLeftAndModifySelection(nil) }) { document?.arrowKey(.left, shifted: true) } }
                .keyboardShortcut(.leftArrow, modifiers: [.shift])
            Button("Select Next Dot") { TextFocus.route(text: { $0.moveRightAndModifySelection(nil) }) { document?.arrowKey(.right, shifted: true) } }
                .keyboardShortcut(.rightArrow, modifiers: [.shift])
            Button("Snap Up to Raga Degree") { TextFocus.route(text: { $0.moveUpAndModifySelection(nil) }) { document?.arrowKey(.up, sargam: true) } }
                .keyboardShortcut(.upArrow, modifiers: [.shift])
            Button("Snap Down to Raga Degree") { TextFocus.route(text: { $0.moveDownAndModifySelection(nil) }) { document?.arrowKey(.down, sargam: true) } }
                .keyboardShortcut(.downArrow, modifiers: [.shift])
            Button("Scroll Left Half a View") { TextFocus.route(text: { TextFocus.type("[", into: $0) }) { document?.scrollView(byFraction: -0.5) } }
                .keyboardShortcut("[", modifiers: [])
                .disabled(document == nil)
            Button("Scroll Right Half a View") { TextFocus.route(text: { TextFocus.type("]", into: $0) }) { document?.scrollView(byFraction: 0.5) } }
                .keyboardShortcut("]", modifiers: [])
                .disabled(document == nil)
            Button("Zoom In") { document?.zoom(by: 1.5) }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(document == nil)
            Button("Zoom Out") { document?.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(document == nil)
        }
    }
}

struct WindowModelKey: FocusedValueKey { typealias Value = WindowModel }
extension FocusedValues {
    var windowModel: WindowModel? {
        get { self[WindowModelKey.self] }
        set { self[WindowModelKey.self] = newValue }
    }
}

/// One window: creates its `WindowModel` and hands it (and the shared app model) down.
struct WindowRoot: View {
    let app: AppModel
    let content: WindowContent?
    @State private var window: WindowModel

    init(app: AppModel, content: WindowContent?) {
        self.app = app
        self.content = content
        _window = State(initialValue: WindowModel(app: app))
    }

    var body: some View {
        RootView(content: content)
            .environment(app)
            .environment(window)
            .focusedSceneValue(\.windowModel, window)
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.openWindow) private var openWindow
    /// What the window was opened with (nil: the default window, the library).
    let content: WindowContent?
    /// The scripted IDTAP_* checks run once per launch, in the first window, not in every window.
    @MainActor static var debugHooksRan = false

    // The scripted checks (IDTAP_*_TEST and friends) are in TestHooks.swift, Debug builds only.

    private var unsavedTitle: String {
        "Unsaved changes. " + (window.pendingNavigation?.question ?? "")
    }

    var body: some View {
        Group {
            if let doc = window.document {
                EditorScreen(document: doc)
            } else {
                LibraryView()
                    .navigationTitle("Transcriptions")
            }
        }
        .toolbar { NavigationToolbar() }
        #if os(macOS)
        .background(WindowCloseGuardInstaller(model: window).frame(width: 0, height: 0))
        #endif
        .alert(unsavedTitle, isPresented: Binding(
            get: { window.pendingNavigation != nil },
            set: { if !$0 { window.cancelNavigation() } }
        )) {
            let verb = window.pendingNavigation?.verb ?? "Go"
            // Read the navigation now: dismissing the prompt clears it before the task runs.
            if window.document?.canSave == true {
                Button("Save and \(verb)") { let nav = window.pendingNavigation; Task { await window.saveAndContinueNavigation(nav) } }
            }
            Button("\(verb) Without Saving") { let nav = window.pendingNavigation; Task { await window.discardAndContinueNavigation(nav) } }
            Button("Cancel", role: .cancel) { window.cancelNavigation() }
        } message: {
            Text("Your edits are kept as a draft on this Mac and offered again when you reopen the piece.")
        }
        .alert("\(window.deleteOpenPieceVerb ?? "Delete") “\(window.document?.summary.title ?? "")”?",
               isPresented: Binding(get: { window.confirmDeleteOpenPiece }, set: { window.confirmDeleteOpenPiece = $0 })) {
            Button(window.deleteOpenPieceVerb ?? "Delete", role: .destructive) { Task { await window.deleteOpenPiece() } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(window.deleteOpenPieceVerb == "Delete"
                 ? "It closes and is removed from swara.studio. This cannot be undone."
                 : "It closes and goes to the Trash with its recording; you can get it back from there."
                   + (window.document?.isDirty == true ? " Unsaved edits are not kept." : ""))
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { window.lastError != nil },
            set: { if !$0 { window.lastError = nil } }
        )) {
            Button("OK") { window.lastError = nil }
        } message: {
            Text(window.lastError ?? "")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { appearsActive && app.lastError != nil },
            set: { if !$0 { app.lastError = nil } }
        )) {
            Button("OK") { app.lastError = nil }
        } message: {
            Text(app.lastError ?? "")
        }
        .task {
            app.register(window)
            // A window opened for a piece (Open in New Window, or restored at launch) opens it.
            if case .piece(let id, _) = content, window.document == nil {
                if app.summary(for: id) == nil, app.user == nil { await app.restoreSession() }
                if let s = app.summary(for: id) {
                    app.summariesForNewWindows[id] = nil
                    await window.open(s)
                } else {
                    window.lastError = "That transcription is not in your library. Sign in, then open it again."
                }
            }
            #if DEBUG || IDTAP_TEST_HOOKS
            guard !Self.debugHooksRan else { return }
            Self.debugHooksRan = true
            await Self.runTestHooks(app: app, window: window, openWindow: openWindow)   // TestHooks.swift
            #endif
        }
    }
}
