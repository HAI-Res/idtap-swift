import IDTAPAPI
import SwiftUI
import AVFoundation
import IDTAPAudio
import IDTAPCore
import IDTAPScore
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
        // Window ▸ Analyzer (⌥⌘A, #20): one window, following the transcription in front.
        Window("Analyzer", id: AnalyzerView.windowID) {
            AnalyzerView(app: model)
        }
        .defaultSize(width: 1100, height: 720)

        // The app's Settings window (⌘,); the toolbar gear shows the same view in a popover.
        Settings { SettingsView().padding(.vertical, 8) }
        // File > Set Up Models…: download and install what transcription on this Mac needs.
        Window("Set Up Models", id: "model-setup") { ModelSetupView(app: model) }
            .windowResizability(.contentSize)
        #endif
    }
}

/// The menu bar's commands. They act on the window in front (its piece, its history).
struct EditorCommands: Commands {
    let app: AppModel
    @FocusedValue(\.windowModel) private var window
    @Environment(\.openWindow) private var openWindow
    private var document: DocumentSession? { window?.document }

    /// Go ▸ Transcription Library / Recording Library: the library window, showing that half.
    private func showLibrary(_ kind: LibraryKind) {
        app.libraryKind = kind
        Task { await window?.showLibrary() }
    }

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
            Button("Set Up Models…") { openWindow(id: "model-setup") }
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
        #if os(macOS)
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updates.shared.check() }
                .disabled(!Updates.shared.enabled)
        }
        #endif
        CommandGroup(after: .help) {
            Button("Keys & Mouse") { document?.showKeysReference = true }
                .disabled(document == nil)
        }
        CommandGroup(before: .windowList) {
            Button("Analyzer") { openWindow(id: AnalyzerView.windowID) }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Go") {
            Button(window?.backStack.last.map { "Back to \($0.title)" } ?? "Back") { Task { await window?.goBack() } }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(!(window?.canGoBack ?? false))
            Button(window?.forwardStack.last.map { "Forward to \($0.title)" } ?? "Forward") { Task { await window?.goForward() } }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(!(window?.canGoForward ?? false))
            Divider()
            Button("Transcription Library") { showLibrary(.transcriptions) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(window == nil || (window?.currentPage == .library && app.libraryKind == .transcriptions) || window?.isNavigating == true)
            Button("Recording Library") { showLibrary(.recordings) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(window == nil || (window?.currentPage == .library && app.libraryKind == .recordings) || window?.isNavigating == true)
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
            Button("Transcription Info…") { document?.showInfo = true }
                .keyboardShortcut("i", modifiers: [.command])
                .disabled(document?.isEditable != true)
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
            // Several transcriptions in one file, as tracks (#17).
            Button("Add Empty Track…") { document?.showAddTrack = true }
                .disabled(document?.isEditable != true)
            Button("Transcribe into New Track…") { document?.showModelTrack = true }
                .disabled(document?.isEditable != true || document?.transcribableRecording == nil)
            Button("Delete Track…") { document?.showDeleteTrack = true }
                .disabled(document?.isEditable != true || (document?.barTracks.count ?? 0) < 2)
            Divider()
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
            Menu("Shape") {
                let shapes = document?.editingTrackShapes ?? Instrument.vocalM.possibleTrajectoryIDs
                ForEach(Array(shapes.prefix(8).enumerated()), id: \.offset) { i, id in
                    let key = Character("\(i + 1)")
                    Button(Trajectory.names[id]) { TextFocus.route(text: { TextFocus.type(String(key), into: $0) }) { document?.chooseShape(number: i + 1) } }
                        .keyboardShortcut(KeyEquivalent(key), modifiers: [])
                }
            }
            .disabled(document?.isEditable != true)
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
            Button("Edit Tradition…") { document?.showTradition = true }
                .disabled(!(document?.canEditTradition ?? false))
            #if os(macOS)
            Button("Singer's Voice…") { document?.showVoice = true }
                .disabled(document?.canMakeVoice != true)
            #endif
            if document?.editingTrackIsSitar == true, let d = document {
                Divider()
                Toggle("New Trajectories Start with a Pluck", isOn: Binding(get: { d.drawPluck }, set: { d.drawPluck = $0 }))
                Toggle("New Trajectories End with a Dampen", isOn: Binding(get: { d.drawDampen }, set: { d.drawDampen = $0 }))
            }
            Divider()
            Button("Escape: Clear Selection, Back to Select") { TextFocus.escape { document?.escapeKey() } }
                .keyboardShortcut(.escape, modifiers: [])
        }
        CommandMenu("Transport") {
            Button(document?.isPlaying == true ? "Pause" : "Play") { TextFocus.route(text: { TextFocus.type(" ", into: $0) }) { document?.togglePlay() } }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(document == nil)
            Toggle("Return Playhead on Pause", isOn: Binding(get: { document?.playheadReturn ?? false }, set: { document?.playheadReturn = $0 }))
                .disabled(document == nil)
            Divider()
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

    // The scripted checks (IDTAP_*_TEST and friends) are built into Debug only. Some act on the
    // library they run in, so they also refuse to run without IDTAP_LOCAL_LIBRARY_DIR. For timing
    // in an optimised build: xcodebuild -configuration Release
    //   SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) IDTAP_TEST_HOOKS'
    #if DEBUG || IDTAP_TEST_HOOKS
    /// IDTAP_NEW_TEST: File ▸ New Transcription… brings up its sheet; a new transcription
    /// without a recording opens empty at the asked length, takes a drawn trajectory, saves to
    /// its file and reopens with it; Add Recording… plays the file at once and keeps the
    /// length when the recording is shorter; a new transcription made with a recording is the
    /// recording's length and plays it on opening. Exit 0 if every step held.
    @MainActor static func newTranscriptionTest(app: AppModel, window: WindowModel, audio: URL) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("new: \(cond ? "ok  " : "FAIL") \(step)") }
        func waitReady() async { for _ in 0..<60 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) } }
        // The sheet (as the menu item does it: back to the library first).
        await window.showLibrary()
        window.showNewTranscription = true
        try? await Task.sleep(for: .milliseconds(800))
        check("New Transcription… shows its sheet", window.nsWindow?.attachedSheet != nil)
        if let out = ProcessInfo.processInfo.environment["IDTAP_SHEET_SNAPSHOT"], let v = window.nsWindow?.attachedSheet?.contentView,
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        window.showNewTranscription = false
        try? await Task.sleep(for: .milliseconds(500))
        // 1. Without a recording: 2 minutes, empty.
        guard let item = try? app.local.createTranscription(title: "Scripted new", ragaName: "Yaman", fundamental: 220,
                                                            instrument: .vocalM, duration: 120) else { check("created", false); exit(1) }
        check("the file is in the library (\(item.url.lastPathComponent))", app.local.items.contains { $0.url == item.url })
        await window.open(item.summary); await waitReady()
        guard let doc = window.document, doc.isReady, let m = doc.piece?.model else { check("it opens", false); exit(1) }
        check("it opens empty and editable, 120 s (\(m.durTot ?? -1))", doc.isEditable && doc.canSave && abs((m.durTot ?? 0) - 120) < 1e-6
              && (doc.piece?.display.trajectories.allSatisfy(\.isSilent) ?? false))
        check("no recording yet", doc.recordingFileName == nil)
        // Draw one bend and save.
        let lf = log2(220.0)
        doc.editMode = .draw
        doc.drawShapeID = 1
        doc.pendingPoints = [TrajectoryPoint(time: 10, logFreq: lf), TrajectoryPoint(time: 11, logFreq: lf + 0.25)]
        doc.commitPendingPoints()
        let drawn = doc.piece?.display.trajectories.filter { !$0.isSilent }.count ?? 0
        check("a drawn bend goes in (\(drawn))", drawn == 1)
        await doc.save()
        let saved = (try? Data(contentsOf: item.url)).flatMap { try? JSONValue.parse($0) }.map { Piece.fromJSON($0) }
        check("⌘S writes it to the file (\(saved?.phraseGrid.first?.first?.trajectories.map(\.id) ?? []))",
              saved?.phraseGrid.first?.first?.trajectories.contains { $0.id == 1 } == true && !doc.isDirty)
        // 2. Add a (shorter) recording.
        await doc.addRecording(from: audio)
        check("Add Recording… plays it at once (\(doc.recordingFileName ?? "-"), \(doc.recordingDuration ?? -1) s)",
              doc.recordingFileName != nil && abs((doc.recordingDuration ?? 0) - 24) < 0.1)
        check("a shorter recording keeps the 120 s", abs((doc.piece?.model?.durTot ?? 0) - 120) < 1e-6)
        check("the copy sits beside it", LocalLibrary.recordingURL(for: item.url) != nil)
        // Reopen: the recording comes back with it.
        await window.showLibrary()
        await window.open(item.summary); await waitReady()
        check("reopened, it plays its recording again (\(window.document?.recordingFileName ?? "-"))",
              window.document?.recordingFileName != nil && abs((window.document?.recordingDuration ?? 0) - 24) < 0.1)
        // #18: Transcription Info — title, singer, location as one edit, saved in the file.
        if let d = window.document, let rec = LocalLibrary.recordingURL(for: item.url) {
            check("a new file's location counts as unset (\(d.piece?.model?.location ?? "-") → \"\(d.location)\")", d.location.isEmpty)
            window.document?.showInfo = true
            try? await Task.sleep(for: .milliseconds(600))
            check("⌘I shows the Transcription Info sheet", window.nsWindow?.attachedSheet != nil)
            if let out = ProcessInfo.processInfo.environment["IDTAP_INFO_SNAPSHOT"], let v = window.nsWindow?.attachedSheet?.contentView,
               let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            window.document?.showInfo = false
            try? await Task.sleep(for: .milliseconds(400))
            let undoBefore = d.undoTitle
            d.setInfo(title: "Scripted renamed", singer: "Test Singer", location: "Test Room")
            check("one undoable edit (\(d.undoTitle))", d.undoTitle == "Undo Transcription info" && undoBefore != d.undoTitle)
            check("the window title and subtitle follow (\(d.displayTitle) — \(d.subtitle(currentUserID: nil)))",
                  d.displayTitle == "Scripted renamed" && d.subtitle(currentUserID: nil) == "Yaman · Test Singer · Test Room")
            await d.save()
            let f = (try? Data(contentsOf: item.url)).flatMap { try? JSONValue.parse($0) }.map { Piece.fromJSON($0) }
            check("⌘S saves them in the file (\(f?.title ?? "-"), \(f?.soloist ?? "-"), \(f?.location ?? "-"))",
                  f?.title == "Scripted renamed" && f?.soloist == "Test Singer" && f?.location == "Test Room")
            app.local.reload()
            let row = app.local.items.first { $0.url == item.url }
            check("the library shows them (\(row?.summary.title ?? "-"), \(row?.summary.soloist ?? "-"), \(row?.summary.location ?? "-"))",
                  row?.summary.title == "Scripted renamed" && row?.summary.soloist == "Test Singer" && row?.summary.location == "Test Room")
            check("voice pooling finds the recording at that location",
                  LocalLibrary.recordings(atLocation: "test room", singer: "Test Singer").contains { $0.lastPathComponent == rec.lastPathComponent }
                  && LocalLibrary.locations().contains("Test Room"))
            d.undo()
            check("undo restores all three (\(d.displayTitle), \"\(d.singer)\", \"\(d.location)\")",
                  d.displayTitle != "Scripted renamed" && d.singer.isEmpty && d.location.isEmpty)
            d.redo()
            d.setInfo(location: "")
            check("a location cleared to nothing stays cleared (\"\(d.location)\")", d.location.isEmpty)
            d.undo()
            // Right-click: the canvas and the ruler offer it; the item shows the sheet.
            let canvasItem = d.contextMenu(trajectory: nil, marker: nil, time: 50, logFreq: log2(220)).first { $0.title.hasPrefix("Transcription Info") }
            let rulerItem = d.rulerMenu(time: 50, tolerance: 0.1).first { $0.title.hasPrefix("Transcription Info") }
            check("right-clicking the canvas or the ruler offers Transcription Info…", canvasItem != nil && rulerItem != nil)
            canvasItem?.action()
            try? await Task.sleep(for: .milliseconds(600))
            check("and it shows the sheet", window.nsWindow?.attachedSheet != nil && d.showInfo)
            d.showInfo = false
            try? await Task.sleep(for: .milliseconds(400))
            await d.save()          // leave it as saved, so the next file opens in this window
        } else { check("#18: the reopened file has its recording", false) }
        // 3. With a recording from the start: the recording's length.
        await window.showLibrary()
        guard let withAudio = try? app.local.createTranscription(title: "Scripted with audio", ragaName: "Bhairavi", fundamental: 233,
                                                                 instrument: .sitar, duration: 600, recording: audio) else { check("created with audio", false); exit(1) }
        await window.open(withAudio.summary); await waitReady()
        let d2 = window.document
        check("made with a recording: its length (\(d2?.piece?.model?.durTot ?? -1) s), playing it (\(d2?.recordingFileName ?? "-"))",
              abs((d2?.piece?.model?.durTot ?? 0) - 24) < 0.1 && d2?.recordingFileName != nil)
        check("raga and Sa as asked (\(d2?.piece?.model?.raga.name ?? "-"), \(d2?.piece?.model?.raga.fundamental ?? -1))",
              d2?.piece?.model?.raga.name == "Bhairavi" && abs((d2?.piece?.model?.raga.fundamental ?? 0) - 233) < 1e-6)
        // #18: the library's right-click Transcription Info… on a file no window has open.
        do {
            try LocalLibrary.setInfo(of: item.url, title: "From the library", singer: "Lib Singer", location: "Lib Room")
            app.local.reload()
            let r = app.local.items.first { $0.url == item.url }?.summary
            let f = (try? Data(contentsOf: item.url)).flatMap { try? JSONValue.parse($0) }.map { Piece.fromJSON($0) }
            check("the library's Transcription Info writes the closed file (\(r?.title ?? "-"), \(r?.soloist ?? "-"), \(r?.location ?? "-"))",
                  r?.title == "From the library" && r?.soloist == "Lib Singer" && r?.location == "Lib Room"
                  && f?.phraseGrid.first?.first?.trajectories.contains { $0.id == 1 } == true)
        } catch { check("the library's Transcription Info writes the closed file (\(error))", false) }
        exit(ok ? 0 : 1)
    }

    /// A PNG of the front window, with each timeline's Metal picture pasted in (cacheDisplay
    /// paints a CAMetalLayer black). False if there is no window.
    @MainActor @discardableResult static func writeWindowSnapshot(to out: String) -> Bool {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        guard let nsw = NSApplication.shared.windows.first(where: { $0.contentView != nil }),
              let view = nsw.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            log("snapshot: no window"); return false
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let g = NSGraphicsContext(bitmapImageRep: rep) {
            func timelines(_ v: NSView) -> [IDTAPCanvas.TimelineView] {
                (v as? IDTAPCanvas.TimelineView).map { [$0] } ?? v.subviews.flatMap(timelines)
            }
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            for tv in timelines(view) {
                guard let img = tv.snapshotImage(scale: scale) else { continue }
                let r = tv.convert(tv.bounds, to: view)
                // The rep's context is in points with a bottom-left origin.
                let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
                g.cgContext.draw(img, in: CGRect(x: r.minX, y: y, width: r.width, height: r.height))
            }
            // Open popovers are windows of their own; paint them in where they sit.
            let content = nsw.contentRect(forFrameRect: nsw.frame)
            for w in NSApplication.shared.windows where w !== nsw && w.isVisible && String(describing: type(of: w)).contains("Popover") {
                guard let pv = w.contentView?.superview ?? w.contentView,
                      let prep = pv.bitmapImageRepForCachingDisplay(in: pv.bounds) else { continue }
                pv.cacheDisplay(in: pv.bounds, to: prep)
                guard let img = prep.cgImage else { continue }
                let f = w.frame
                g.cgContext.draw(img, in: CGRect(x: f.minX - content.minX, y: f.minY - content.minY,
                                                 width: f.width, height: f.height))
            }
            g.flushGraphics()
        }
        guard let data = rep.representation(using: .png, properties: [:]) else { log("snapshot: no png"); return false }
        try? data.write(to: URL(fileURLWithPath: out))
        log("snapshot: wrote \(out) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        return true
    }

    /// IDTAP_LOCAL_MEDIA_TEST=<transcription JSON>, IDTAP_LOCAL_MEDIA_AUDIO=<its recording>
    /// (+ IDTAP_LOCAL_LIBRARY_DIR): a transcription on this Mac with a recording gets a
    /// spectrogram (the server's 361 rows, ~15 ms columns) and a melograph made here, in the
    /// background; reopened, both come from the cache at once. IDTAP_LOCAL_MEDIA_SNAPSHOT=<png>
    /// pictures it with the spectrogram on. Exit 0 if every step held.
    @MainActor static func localMediaTest(app: AppModel, window: WindowModel, piece: URL, audio: URL) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("media: \(cond ? "ok  " : "FAIL") \(step)") }
        guard let item = app.local.importFiles([piece]).imported.first else { check("imported", false); exit(1) }
        try? app.local.attachRecording(audio, to: item.url)
        if let rec = LocalLibrary.recordingURL(for: item.url), let key = LocalMedia.key(for: rec) {   // start uncached
            for ext in ["spec", "melo"] { try? FileManager.default.removeItem(at: LocalMedia.cacheFolder.appendingPathComponent(key + "." + ext)) }
        }
        let t0 = Date()
        await window.open(item.summary)
        for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let doc = window.document, doc.isReady else { check("it opens", false); exit(1) }
        for _ in 0..<600 where doc.spectrogram == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let made: Double = Date().timeIntervalSince(t0)
        let dur: Double = doc.recordingDuration ?? 0
        guard let sp = doc.spectrogram, let me = doc.melograph else { check("a spectrogram and melograph are made", false); exit(1) }
        let shapeOK: Bool = sp.rows == 361 && abs(Double(sp.cols) * 0.015102 - dur) < 0.01 * dur && abs(sp.duration - dur) < 0.05 && me.chunks.count > 5
        check("made in \(String(format: "%.1f", made)) s: spectrogram \(sp.rows)×\(sp.cols) for \(String(format: "%.1f", dur)) s, melograph \(me.chunks.count) lines", shapeOK)
        let sa: Double = log2(doc.piece?.model?.raga.fundamental ?? 1)
        let pts: [SIMDPoint] = me.chunks.flatMap { $0 }
        let inRange: Int = pts.filter { $0.lf > sa - 1.2 && $0.lf < sa + 2.2 }.count
        check("the pitch trace sits around the piece's Sa (\(inRange) of \(pts.count) points within Sa−1.2…+2.2 oct)",
              Double(inRange) > 0.9 * Double(pts.count))
        check("it says so (\(doc.lastEditMessage ?? "-"))", doc.lastEditMessage?.contains("made on this Mac") == true)
        if let out = ProcessInfo.processInfo.environment["IDTAP_LOCAL_MEDIA_SNAPSHOT"] {
            doc.showSpectrogram = true
            try? await Task.sleep(for: .seconds(1.5))
            writeWindowSnapshot(to: out)
            // IDTAP_LOCAL_MEDIA_SERVER=<media-cache folder of the same recording>: the server's
            // spectrogram in the same view, for comparison (<out>-server.png).
            if let dir = ProcessInfo.processInfo.environment["IDTAP_LOCAL_MEDIA_SERVER"].map({ URL(fileURLWithPath: $0) }),
               let shape = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("spec_shape.json")))) as? [String: Any],
               let rc = shape["shape"] as? [Int], let bytes = try? Data(contentsOf: dir.appendingPathComponent("spec_data.u8")) {
                let ours = doc.spectrogram
                doc.spectrogram = SpectrogramData(rows: rc[0], cols: rc[1], bytes: bytes, logFreqMin: log2(75), logFreqMax: log2(2400), duration: sp.duration)
                try? await Task.sleep(for: .seconds(1.5))
                writeWindowSnapshot(to: out.replacingOccurrences(of: ".png", with: "-server.png"))
                doc.spectrogram = ours
            }
            doc.showSpectrogram = false
        }
        // Reopen: from the cache.
        await window.showLibrary()
        let t1 = Date()
        await window.open(item.summary)
        for _ in 0..<100 where window.document?.isReady != true || window.document?.spectrogram == nil { try? await Task.sleep(for: .milliseconds(50)) }
        let again: Double = Date().timeIntervalSince(t1)
        let same: Bool = window.document?.spectrogram?.cols == sp.cols && window.document?.melograph == me
        check("reopened, it comes from the cache (\(String(format: "%.2f", again)) s, same size)", same && again < 3)
        exit(ok ? 0 : 1)
    }

    /// IDTAP_VOICE_TEST=<transcription JSON>, IDTAP_VOICE_AUDIO=<its recording> (+ IDTAP_LOCAL_LIBRARY_DIR):
    /// a transcription on this Mac with a recording has no voice of its own; Make Voice runs the
    /// voice helper (hum removal, then atsl pass 1) and plays the vocal track in it; the switch
    /// goes back to the default voice and returns; reopened, the voice comes back from beside the
    /// recording. Exit 0 if every step held.
    @MainActor static func voiceTest(app: AppModel, window: WindowModel, piece: URL, audio: URL) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("voice: \(cond ? "ok  " : "FAIL") \(step)") }
        check("the voice model is set up (\(ModelSetup.voiceProblem() ?? "yes"))", ModelSetup.voiceProblem() == nil)
        guard let item = app.local.importFiles([piece]).imported.first else { check("imported", false); exit(1) }
        try? app.local.attachRecording(audio, to: item.url)
        await window.open(item.summary)
        for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let doc = window.document, doc.isReady, let rec = LocalLibrary.recordingURL(for: item.url) else { check("it opens with its recording", false); exit(1) }
        check("no voice of its own yet", doc.recordingVoice == nil)
        let t0 = Date()
        await doc.makeRecordingVoice()
        guard let v = doc.recordingVoice else { check("Make Voice makes one (\(doc.lastEditMessage ?? "-"))", false); exit(1) }
        let sane = (0.2...0.95).contains(v.openPhase) && (0...40).contains(v.tiltDb) && (0.6...1.6).contains(v.tractScale) && (0.3...3).contains(v.bandwidthScale)
        check(String(format: "Make Voice in %.0f s: open %.2f, tilt %.1f dB, tract ×%.2f, bw ×%.2f", Date().timeIntervalSince(t0), v.openPhase, v.tiltDb, v.tractScale, v.bandwidthScale), sane)
        let presetURL = LocalLibrary.voicePresetURL(for: rec)
        let preset = (try? Data(contentsOf: presetURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let madeBy = preset?["made_by"] as? [String: Any]
        check("kept beside the recording, with what made it (\(presetURL.lastPathComponent); atsl \((madeBy?["atsl_commit"] as? String)?.prefix(7) ?? "-"), hum \(madeBy?["hum_removed_hz"] ?? "-"))",
              preset != nil && madeBy?["checkpoint_sha1"] as? String == "16231602d532dda5b7ba796b5537126f0e55d11a")
        check("the vocal track sings in it", doc.useRecordingVoice)
        // IDTAP_VOICE_RENDER=<folder>: the transcription's vocal synth in the default voice and in
        // the recording's voice, offline, as default.wav / recording-voice.wav, for listening.
        if let dir = ProcessInfo.processInfo.environment["IDTAP_VOICE_RENDER"], let score = doc.piece?.score {
            var rms: [Double] = []
            let voices: [(String, VocalVoice)] = [("default", VocalVoice.neutral), ("recording-voice", v)]
            for (name, voice) in voices {
                guard let e = try? AudioEngine(sampleRate: 44_100) else { continue }
                for (i, t) in score.tracks.enumerated() where t.instrument == .vocalMale || t.instrument == .vocalFemale { e.setVoice(track: i, voice) }
                e.load(score: score)
                let dur = doc.piece?.duration ?? 10
                let mono = e.renderOffline(duration: dur)   // (the left channel; the voice is centred)
                var energy = 0.0
                for x in mono { energy += Double(x) * Double(x) }
                rms.append((energy / Double(max(mono.count, 1))).squareRoot())
                let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".wav")
                if let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
                   let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(mono.count)) {
                    buf.frameLength = AVAudioFrameCount(mono.count)
                    mono.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }
                    try? AVAudioFile(forWriting: url, settings: fmt.settings).write(from: buf)
                }
            }
            check("rendered both voices to \(dir) (RMS \(rms.map { String(format: "%.4f", $0) }))", rms.count == 2 && rms.allSatisfy { $0 > 0 })
        }
        doc.useRecordingVoice = false
        check("the switch goes back to the default voice", !doc.useRecordingVoice && doc.recordingVoice == v)
        doc.useRecordingVoice = true
        await window.showLibrary()
        await window.open(item.summary)
        for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        check("reopened, the voice comes back from beside the recording", window.document?.recordingVoice == v)
        // IDTAP_VOICE_POOL=<audio>,<audio>…: more recordings of the same singer. The transcription
        // gets a Singer; Make Voice pools every recording labelled with it into the singer's voice,
        // which another transcription of that singer then plays in.
        if let more = ProcessInfo.processInfo.environment["IDTAP_VOICE_POOL"]?.split(separator: ",").map({ URL(fileURLWithPath: String($0)) }),
           let d2 = window.document {
            let name = "Test Singer"
            d2.setSinger(name)
            await d2.save()
            check("the Singer label is saved (\(d2.singer)); no singer voice yet, so still the recording's", d2.singer == name && d2.voiceSource == .recording)
            var others: [LocalLibrary.Item] = []
            for (k, audio) in more.enumerated() {
                guard var it = try? app.local.createTranscription(title: "Pool take \(k + 2)", ragaName: "Bilawal", fundamental: 146,
                                                                   instrument: .vocalM, duration: 10, recording: audio) else { continue }
                if let data = try? Data(contentsOf: it.url), var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    obj["soloist"] = name
                    try? JSONSerialization.data(withJSONObject: obj).write(to: it.url, options: .atomic)
                }
                app.local.reload()
                it = app.local.items.first { $0.url == it.url } ?? it
                others.append(it)
            }
            let recs = d2.voiceRecordings
            check("Make Voice will pool \(recs.count) recordings of \(name)", recs.count == 1 + more.count)
            await d2.makeRecordingVoice()
            let pooled = d2.recordingVoice
            check("pooled into the singer's voice from \(d2.voiceMaker.chunks) stretches (\(d2.lastEditMessage ?? "-"))",
                  d2.voiceSource == .pooled(singer: name, location: "") && pooled != nil && pooled != v && d2.voiceMaker.chunks > 0)
            let made = (try? Data(contentsOf: LocalLibrary.singerVoiceURL(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let used = (made?["made_by"] as? [String: Any])?["recordings"] as? [String]
            check("kept as \(LocalLibrary.singerVoiceURL(name).lastPathComponent), made from \(used?.count ?? 0) recordings", used?.count == recs.count)
            if let other = others.first {
                await window.showLibrary()
                await window.open(other.summary)
                for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                check("another transcription of \(name) plays in the singer's voice", window.document?.recordingVoice == pooled && window.document?.voiceSource == .pooled(singer: name, location: ""))
                // IDTAP_VOICE_OTHER=<audio>: one more recording of the singer, somewhere else. With
                // locations, open phase and bandwidth pool all four; tilt and tract come from the
                // recordings at the same location only.
                if let otherAudio = ProcessInfo.processInfo.environment["IDTAP_VOICE_OTHER"].map({ URL(fileURLWithPath: $0) }),
                   let pooled, let d3 = window.document {
                    for it in [item] + others { if let r = LocalLibrary.recordingURL(for: it.url) { LocalLibrary.setLocation("Memorial Dr", ofRecording: r) } }
                    guard let archive = try? app.local.createTranscription(title: "Archive take", ragaName: "Bilawal", fundamental: 146,
                                                                           instrument: .vocalM, duration: 10, recording: otherAudio),
                          let archiveRec = LocalLibrary.recordingURL(for: archive.url) else { check("archive take", false); exit(1) }
                    if let data = try? Data(contentsOf: archive.url), var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                        obj["soloist"] = name
                        try? JSONSerialization.data(withJSONObject: obj).write(to: archive.url, options: .atomic)
                    }
                    LocalLibrary.setLocation("Archive", ofRecording: archiveRec)
                    app.local.reload()
                    await window.showLibrary()
                    await window.open(others[0].summary)
                    for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                    guard let d4 = window.document else { exit(1) }
                    check("Location is read from the recording (\(d4.location)); \(d4.voiceRecordings.count) recordings of \(name), \(d4.locationRecordings.count) at Memorial Dr",
                          d4.location == "Memorial Dr" && d4.voiceRecordings.count == 4 && d4.locationRecordings.count == 3)
                    await d4.makeRecordingVoice()
                    guard let both = d4.recordingVoice else { check("made (\(d4.lastEditMessage ?? "-"))", false); exit(1) }
                    check(String(format: "tilt and tract from the 3 Memorial Dr recordings (%.2f dB, ×%.3f = %.2f dB, ×%.3f)", both.tiltDb, both.tractScale, pooled.tiltDb, pooled.tractScale),
                          abs(both.tiltDb - pooled.tiltDb) < 1e-6 && abs(both.tractScale - pooled.tractScale) < 1e-6
                          && d4.voiceSource == .pooled(singer: name, location: "Memorial Dr"))
                    check(String(format: "open phase and bandwidth from all 4 (%.3f, ×%.3f; the 3 alone gave %.3f, ×%.3f)", both.openPhase, both.bandwidthScale, pooled.openPhase, pooled.bandwidthScale),
                          both.openPhase != pooled.openPhase || both.bandwidthScale != pooled.bandwidthScale)
                    await window.showLibrary()
                    app.local.reload()
                    if let a = app.local.items.first(where: { $0.url == archive.url }) { await window.open(a.summary) }
                    for _ in 0..<100 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                    guard let d5 = window.document else { exit(1) }
                    await d5.makeRecordingVoice()
                    let av = d5.recordingVoice
                    check(String(format: "the Archive take: the singer's open phase and bandwidth, its own tilt and tract (%.2f dB, ×%.3f)", av?.tiltDb ?? -1, av?.tractScale ?? -1),
                          av?.openPhase == both.openPhase && av?.bandwidthScale == both.bandwidthScale
                          && (av?.tiltDb != both.tiltDb || av?.tractScale != both.tractScale))
                    _ = d3
                }
                if let shot = ProcessInfo.processInfo.environment["IDTAP_VOICE_SNAPSHOT"] {
                    try? await Task.sleep(for: .seconds(1.5))
                    writeWindowSnapshot(to: shot)
                }
            }
        }
        exit(ok ? 0 : 1)
    }

    /// IDTAP_SERVER_REC_TEST=1 (+ IDTAP_LOCAL_LIBRARY_DIR): New Transcription with a recording
    /// already on swara.studio (read-only server calls): the recordings this session can open are
    /// listed; a short vocal one makes a transcription on this Mac that names it (audioID) and
    /// opens with the server's recording and spectrogram; with the model, its audio is downloaded
    /// to the media cache, transcribed, and the result names the same recording. Exit 0 if held.
    @MainActor static func serverRecordingTest(app: AppModel, window: WindowModel) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("serverrec: \(cond ? "ok  " : "FAIL") \(step)") }
        let recs: [RecordingSummary]
        do { recs = try await app.viewableRecordings() } catch { check("list the recordings (\(error))", false); exit(1) }
        let vocal = recs.filter { ($0.soloInstrument ?? "").hasPrefix("Vocal") && ($0.duration ?? 0) > 20 && ($0.duration ?? 0) < 240 }
        if let shot = ProcessInfo.processInfo.environment["IDTAP_PICKER_SNAPSHOT"] {   // the picker, drawn off screen
            let host = NSHostingView(rootView: ServerRecordingPicker { _ in }.environment(app))
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
            let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = host
            win.orderFront(nil)
            try? await Task.sleep(for: .seconds(4))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot))
            }
            win.orderOut(nil)
        }
        check("\(recs.count) recordings this session can open, \(vocal.count) short vocal ones", !recs.isEmpty && !vocal.isEmpty)
        guard let r = vocal.min(by: { ($0.duration ?? 0) < ($1.duration ?? 0) }) else { exit(1) }
        log("serverrec: using \(r.id) “\(r.title)” \(r.soloist ?? "-") \(Int(r.duration ?? 0)) s, Sa \(r.saEstimate ?? -1) verified \(r.saVerified)")
        // 1. Without the model.
        guard let item = try? app.local.createTranscription(title: "Server rec test", ragaName: r.raagNames.first ?? "Yaman",
                                                            fundamental: r.saEstimate ?? 220, instrument: .vocalM,
                                                            duration: r.duration ?? 60, audioID: r.id) else { check("created", false); exit(1) }
        check("the transcription on this Mac names the recording (\(item.summary.audioID ?? "-"))", item.summary.audioID == r.id)
        await window.open(item.summary)
        for _ in 0..<300 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        let doc = window.document
        check("it opens with the server's recording (\(String(format: "%.1f", doc?.recordingDuration ?? -1)) s) and spectrogram (\(doc?.spectrogram.map { "\($0.rows)×\($0.cols)" } ?? "none"))",
              doc?.isReady == true && abs((doc?.recordingDuration ?? 0) - (r.duration ?? 0)) < 1.5 && doc?.spectrogram != nil)
        // 2. With the model.
        guard ModelSetup.problem() == nil else { log("serverrec: model not set up; skipping the model part"); exit(ok ? 0 : 1) }
        let audio: URL
        do { audio = try await app.recordingAudio(id: r.id) } catch { check("download (\(error))", false); exit(1) }
        check("downloaded to the media cache (\(audio.lastPathComponent))", FileManager.default.fileExists(atPath: audio.path))
        let t = ModelTranscriber()
        t.start(audio: audio, title: "Server rec model test", raga: r.raagNames.first ?? "Yaman", female: r.soloInstrument == "Vocal (F)", tonic: nil)
        while t.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
        guard case .finished(let out) = t.state else { check("transcribed (\(t.state))", false); exit(1) }
        _ = try? ModelTranscriber.dividePhrases(file: out, at: t.phraseDivisions)
        if let data = try? Data(contentsOf: out), var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            obj["audioID"] = r.id
            try? JSONSerialization.data(withJSONObject: obj).write(to: out, options: .atomic)
        }
        guard let m = app.local.importFiles([out]).imported.first else { check("imported", false); exit(1) }
        await window.showLibrary()
        await window.open(m.summary)
        for _ in 0..<300 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        let d2 = window.document
        let sung = d2?.piece?.display.trajectories.filter { !$0.isSilent }.count ?? 0
        check("the model's transcription names the recording and opens with it: \(sung) sung trajectories, \(t.total) phrases, Sa \(t.tonicHz ?? -1)",
              m.summary.audioID == r.id && d2?.isReady == true && sung > 0 && d2?.spectrogram != nil)
        exit(ok ? 0 : 1)
    }

    /// IDTAP_TRANSCRIBE_TEST: File ▸ Transcribe Recording… brings up the sheet with the model
    /// box ticked; the model helper runs on the recording with the pinned settings, reports
    /// progress, and its transcription opens as a file on this Mac with the recording attached
    /// and sung trajectories in it. A second run is cancelled partway and leaves nothing behind.
    /// Exit 0 if every step held.
    #if canImport(AppKit)
    @MainActor static func traditionTest(app: AppModel, window: WindowModel, out: String, piece: String?) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        // A transcription on this Mac (editable), as Edit Tradition… needs.
        if let piece, let item = app.local.importFiles([URL(fileURLWithPath: piece)]).imported.first {
            await window.open(item.summary)
        }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("tradition: \(cond ? "ok  " : "FAIL") \(step)") }
        for _ in 0..<50 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let doc = window.document, let start = doc.piece?.model else { check("the transcription opens", false); exit(1) }
        func vowels(_ p: Piece?) -> Int {
            (p?.phraseGrid ?? []).flatMap { $0 }.flatMap { $0.trajectoryGrid[0] }.filter { $0.vowel != nil }.count
        }
        let before = vowels(start)
        check("it opens with no tradition set, \(before) vowels, editors shown, editable \(doc.canEditTradition)",
              !start.namesTradition && before > 0 && start.legacyPhonemeEditorsShown && doc.canEditTradition)
        let cost = start.traditionChangeCost(to: .cantonese)
        check("switching to Cantonese states its cost: \(cost.summary)", cost.tracks.first.map { $0.hindiPhonemes > 0 } ?? false)
        doc.applyEdit("Tradition") { try $0.setTradition(.cantonese) }
        check("without clearing nothing changes (\(doc.lastEditMessage ?? "-"))",
              doc.piece?.model?.namesTradition == false && vowels(doc.piece?.model) == before)
        // The sheet opens.
        doc.showTradition = true
        try? await Task.sleep(for: .seconds(1))
        let sheet = window.nsWindow?.attachedSheet
        check("Edit Tradition… opens its sheet", sheet != nil)
        doc.showTradition = false
        try? await Task.sleep(for: .milliseconds(500))
        // Keep a Copy, Then Switch.
        let copy = try? LocalLibrary.saveCopy(of: start, title: "\(doc.displayTitle) (Hindustani copy)")
        let copied = copy.flatMap { try? JSONValue.parse(Data(contentsOf: $0)) }.map { Piece.fromJSON($0) }
        check("a copy keeps the vowels (\(vowels(copied))) without a server id",
              vowels(copied) == before && copied?.id == nil && copied?.system == nil)
        doc.applyEdit("Tradition") { try $0.setTradition(.cantonese, clearingPhonemes: true) }
        let canto = doc.piece?.model
        check("switching clears them (\(vowels(canto)) vowels), Cantonese, editors hidden",
              canto?.tradition == .cantonese && vowels(canto) == 0 && canto?.legacyPhonemeEditorsShown == false)
        doc.undo()
        check("Undo brings them back (\(vowels(doc.piece?.model)))",
              vowels(doc.piece?.model) == before && doc.piece?.model?.namesTradition == false)
        doc.applyEdit("Tradition") { try $0.setTradition(.hindustani) }
        check("Hindustani named explicitly keeps the vowels and the editors",
              doc.piece?.model?.namesTradition == true && vowels(doc.piece?.model) == before
              && doc.piece?.model?.legacyPhonemeEditorsShown == true)
        doc.applyEdit("Tradition") { try $0.setTradition(nil) }
        check("and can be unset again", doc.piece?.model?.namesTradition == false && vowels(doc.piece?.model) == before)
        // A model transcription made for Kurmanji: pitches only.
        let file = URL(fileURLWithPath: out).appendingPathComponent("model-output.json")
        try? start.toJSON().serializedData().write(to: file, options: .atomic)
        do { try LocalLibrary.setTradition(.kurmanji, file: file) } catch { log("tradition: \(error)") }
        let km = (try? JSONValue.parse(Data(contentsOf: file))).map { Piece.fromJSON($0) }
        check("a model file for Kurmanji keeps its \(km.map { $0.allTrajectories(track: 0).count } ?? 0) trajectories, no Hindi vowels",
              km?.tradition == .kurmanji && vowels(km) == 0
              && km?.allTrajectories(track: 0).count == start.allTrajectories(track: 0).count)
        log("tradition: \(ok ? "all ok" : "FAILED")")
        exit(ok ? 0 : 1)
        
    }
    #endif

    @MainActor static func transcribeTest(app: AppModel, window: WindowModel, audio: URL) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("transcribe: \(cond ? "ok  " : "FAIL") \(step)") }
        check("the model is set up (\(ModelSetup.problem() ?? "yes"))", ModelSetup.problem() == nil)
        check("the helper ships in the app (\(ModelSetup.helper?.path ?? "-"))", ModelSetup.helper != nil)
        // The menu item's sheet (its file panel is skipped under this test), then closed again.
        await window.showLibrary()
        window.newTranscriptionWithModel = true
        window.showNewTranscription = true
        try? await Task.sleep(for: .milliseconds(800))
        check("Transcribe Recording… shows its sheet", window.nsWindow?.attachedSheet != nil && !window.newTranscriptionWithModel)
        if let out = ProcessInfo.processInfo.environment["IDTAP_SHEET_SNAPSHOT"], let v = window.nsWindow?.attachedSheet?.contentView,
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        window.showNewTranscription = false
        try? await Task.sleep(for: .milliseconds(500))
        // A full run, as the sheet does it.
        let before = app.local.items.count
        let t = ModelTranscriber()
        let start = Date()
        t.start(audio: audio, title: "Scripted transcription", raga: "Bilawal", female: false, tonic: nil)
        var sawProgress = false
        while t.isRunning { sawProgress = sawProgress || t.done > 0; try? await Task.sleep(for: .milliseconds(200)) }
        guard case .finished(let out) = t.state else { check("it finishes (\(t.state))", false); exit(1) }
        check("it finishes in \(Int(Date().timeIntervalSince(start))) s, Sa \(t.tonicHz ?? -1) (estimated \(t.tonicEstimated)), \(t.total) phrases",
              t.total > 0 && t.tonicEstimated)
        check("progress came in phrase by phrase (\(t.done)/\(t.total))", sawProgress && t.done == t.total)
        log("transcribe: hum removed: \(t.humHz.isEmpty ? "none" : t.humHz.map { String(format: "%.0f", $0) }.joined(separator: ", ") + " Hz")")
        let prov = t.provenance
        let settings = prov["settings"] as? [String: Any] ?? [:]
        check("pinned model and settings (\(prov["model"] ?? "-"), rerank \(settings["rerank"] ?? "-"), \(settings["cutter"] ?? "-"))",
              prov["model"] as? String == "rg_world_tx" && settings["rerank"] as? Int == TranscriptionSettings.pinned.rerank && settings["cutter"] as? String == "voicing")
        let phrases = (try? ModelTranscriber.dividePhrases(file: out, at: t.phraseDivisions)) ?? 0
        check("divided into a phrase per sung phrase (\(phrases) phrases at \(t.phraseDivisions.count) pauses)",
              t.phraseDivisions.count > 0 && phrases == t.phraseDivisions.count + 1)
        guard let item = app.local.importFiles([out]).imported.first else { check("it imports", false); exit(1) }
        // The model's original output is kept, frozen, with what made it (as the sheet does).
        let runDir = try? ModelOutputStore.save(piece: out, decoded: t.decodedURL(for: out), transcription: item.url,
                                                audio: t.audioURL, audioID: nil, provenance: t.provenance,
                                                phraseDivisions: t.phraseDivisions, title: "Scripted transcription")
        let kept = runDir.flatMap { try? Data(contentsOf: $0.appendingPathComponent("provenance.json")) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let audioProv = kept?["audio"] as? [String: Any]
        let keys = ["model", "weights_sha1", "tree_sha1", "settings", "tonic_hz", "tonic_estimated", "app_commit", "created_at"]
        check("the model's output is kept with its provenance (\(runDir?.lastPathComponent ?? "-"); app \(kept?["app_commit"] ?? "-"), audio sha1 \((audioProv?["sha1"] as? String)?.prefix(8) ?? "-"))",
              runDir != nil && keys.allSatisfy { kept?[$0] != nil && !(kept?[$0] is NSNull) } && audioProv?["sha1"] != nil
              && FileManager.default.fileExists(atPath: runDir!.appendingPathComponent("decoded.json").path)
              && ModelOutputStore.runID(for: item.url) == runDir?.lastPathComponent)
        let frozenBefore = runDir.flatMap { try? Data(contentsOf: $0.appendingPathComponent("model_output.json")) }
        check("the kept output is the piece as imported", frozenBefore == (try? Data(contentsOf: out)))
        try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
        try? app.local.attachRecording(audio, to: item.url)
        check("one more file on this Mac (\(app.local.items.count - before))", app.local.items.count == before + 1)
        await window.open(item.summary)
        for _ in 0..<80 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
        let doc = window.document
        let sung = doc?.piece?.display.trajectories.filter { !$0.isSilent }.count ?? 0
        check("it opens editable with \(sung) sung trajectories, playing its recording (\(doc?.recordingFileName ?? "-"))",
              doc?.isEditable == true && sung > 10 && doc?.recordingFileName != nil)
        if let shot = ProcessInfo.processInfo.environment["IDTAP_TRANSCRIBE_SNAPSHOT"] {
            check("the spectrogram is on at open", doc?.showSpectrogram == true)
            for _ in 0..<100 where doc?.spectrogram == nil { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            writeWindowSnapshot(to: shot)
        }
        // The pauses stay silent: every phrase starts with singing, after a silence.
        if let m = doc?.piece?.model {
            let ph = m.phraseGrid[0]
            let silentBefore = ph.dropFirst().indices.filter { i in ph[i - 1].trajectories.last?.id == 12 }.count
            let silentStart = ph.dropFirst().filter { $0.trajectories.first?.id == 12 }.count
            check("each division is inside a pause: silence on both sides (\(silentBefore), \(silentStart) of \(ph.count - 1))",
                  silentBefore == ph.count - 1 && silentStart == ph.count - 1)
            // A phrase's first sung dot is not on the division, so it drags: earlier, into the silence.
            if ph.count > 1, let i = ph[1].trajectories.firstIndex(where: { $0.id != 12 }), i > 0 {
                let loc = TrajectoryLocation(track: 0, phraseIdx: 1, stringIdx: 0, trajIdx: i)
                let t0 = (ph[1].startTime ?? 0) + (ph[1].trajectories[i].startTime ?? 0)
                let moved = m.constrainDragDotTime(at: loc, dot: 0, time: t0 - 0.05)
                check("phrase 2's first sung dot drags into the pause (\(String(format: "%.3f", t0)) → \(String(format: "%.3f", moved)))",
                      abs(moved - (t0 - 0.05)) < 1e-6)
            }
        }
        // An edit and ⌘S change the transcription file, never the kept original.
        if let d = doc, let first = d.piece?.display.trajectories.first(where: { !$0.isSilent }), let runDir {
            d.selectTrajectory(first.id, extend: false)
            d.deleteSelection()
            await d.save()
            let after = try? Data(contentsOf: runDir.appendingPathComponent("model_output.json"))
            let edited = try? Data(contentsOf: item.url)
            check("after an edit and ⌘S the transcription changed and the kept original did not",
                  after == frozenBefore && edited != nil && edited != frozenBefore)
        }
        check("Sa is the estimate (\(doc?.piece?.model?.raga.fundamental ?? -1))",
              abs((doc?.piece?.model?.raga.fundamental ?? 0) - (t.tonicHz ?? -1)) < 0.05)
        if let d = doc { await multiTrackChecks(d, item: item, check: check) }
        // Cancel partway.
        let c = ModelTranscriber()
        c.start(audio: audio, title: "Scripted cancel", raga: "Bilawal", female: false, tonic: 146)
        for _ in 0..<600 where c.done < 2 && c.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        c.cancel()
        for _ in 0..<50 where c.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        check("Cancel stops it (\(c.state))", c.state == .cancelled)
        app.local.reload()
        check("and adds nothing", app.local.items.count == before + 1)
        exit(ok ? 0 : 1)
    }

    /// #17: a hand track and a model track in the transcription just made (part of IDTAP_TRANSCRIBE_TEST).
    @MainActor static func multiTrackChecks(_ d: DocumentSession, item: LocalLibrary.Item, check: (String, Bool) -> Void) async {
        guard let sa = d.piece?.model?.raga.fundamental else { check("multi-track: the transcription is open", false); return }
        // Add Empty Track, then draw into it.
        d.addEmptyTrack(title: "Hand")
        check("Add Empty Track adds track 2 and switches to it (\(d.piece?.model?.instrumentation.count ?? 0) tracks, editing \(d.editingTrack + 1))",
              d.piece?.model?.instrumentation.count == 2 && d.editingTrack == 1 && d.piece?.model?.trackTitles.last == "Hand")
        let lf = log2(sa)
        d.applyEdit("Draw", track: 1) { _ = try $0.insertTrajectory(track: 1, points: [TrajectoryPoint(time: 2, logFreq: lf), TrajectoryPoint(time: 3, logFreq: lf + 0.25)], id: 1) }
        let handSung = d.piece?.model?.phraseGrid[1].flatMap(\.trajectories).filter { $0.id != 12 }.count ?? 0
        check("drawing goes into the hand track (\(handSung) sung)", handSung == 1)
        d.renameTrack(1, title: "Hand (renamed)")
        check("Rename Track renames it in the bar (\(d.barTracks.map(\.name)))", d.barTracks.last?.name == "Hand (renamed)")
        d.undo()
        check("undo restores the title", d.barTracks.last?.name == "Hand")
        // Shape keys 1–8 (vocal tiles: Fixed, Bend: Simple, …, Vibrato).
        d.chooseShape(number: 3)
        check("key 3 picks the third shape for drawing (\(Trajectory.names[d.drawShapeID]))", d.drawShapeID == 2)
        d.chooseShape(number: 8)
        check("key 8 picks Vibrato", d.drawShapeID == 13)
        if let hand = d.piece?.display.trajectories.first(where: { $0.track == 1 && !$0.isSilent }) {
            d.editMode = .select
            d.selection = [hand.id]
            d.chooseShape(number: 4)
            check("with a trajectory selected, key 4 changes its shape (\(d.selectedTrajectory.map { Trajectory.names[$0.id] } ?? "-"))",
                  d.selectedTrajectory?.id == 3)
            // #12: as in the bar and the panel, the key also puts it in edit, so its dots drag.
            check("key 4 also puts it in edit (\(d.editingTrajectoryID == hand.id))", d.editingTrajectoryID == hand.id)
            d.undo(); d.selection = []
        } else { check("the hand track's trajectory is drawn", false) }
        d.chooseShape(number: 2)
        // Transcribe into New Track, as the sheet does it.
        guard let audio = d.transcribableRecording else { check("multi-track: the recording can be transcribed", false); return }
        let t = ModelTranscriber()
        t.start(audio: audio, title: "Model", raga: d.piece?.model?.raga.name ?? "", female: false, tonic: sa)
        while t.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
        guard case .finished(let out) = t.state else { check("multi-track: the model finishes (\(t.state))", false); return }
        _ = try? ModelTranscriber.dividePhrases(file: out, at: t.phraseDivisions)
        guard let added = try? d.addModelTrack(from: out) else { check("Transcribe into New Track adds the model's track", false); return }
        let runDir = try? ModelOutputStore.save(piece: out, decoded: t.decodedURL(for: out), transcription: item.url, track: added.index,
                                                importedTrack: added.phrases, audio: audio, audioID: nil, provenance: t.provenance,
                                                phraseDivisions: t.phraseDivisions, title: "multi-track check")
        try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
        let m = d.piece?.model
        let modelSung = m.map { $0.phraseGrid[added.index].flatMap(\.trajectories).filter { $0.id != 12 }.count } ?? 0
        check("Transcribe into New Track adds track 3 \"Model\" and switches to it (\(modelSung) sung, \(m?.phraseGrid[added.index].count ?? 0) phrases)",
              added.index == 2 && d.editingTrack == 2 && m?.trackTitles == ["", "Hand", "Model"] && modelSung > 10
              && (m?.phraseGrid[2].count ?? 0) > 1)
        // Delete Track: take the hand track out, then undo.
        d.mutedTracks = [2]
        d.deleteTrack(1)
        check("Delete Track takes track 2 out; the model track moves up and keeps its mute (\(d.barTracks.map(\.name)), editing \(d.editingTrack + 1), muted \(d.mutedTracks.sorted()))",
              d.barTracks.map(\.name) == ["Vocal (M)", "Model"] && d.editingTrack == 1 && d.mutedTracks == [1] && d.piece?.model?.validate() == [])
        d.undo(); d.mutedTracks = []; d.editingTrack = 2
        check("undo brings it back", d.barTracks.map(\.name) == ["Vocal (M)", "Hand", "Model"])
        check("the model track used this transcription's Sa (\(t.tonicHz ?? -1) vs \(sa))", !t.tonicEstimated && abs((t.tonicHz ?? 0) - sa) < 0.05)
        check("tracks 1 and 2 are unchanged by it", m?.phraseGrid[1].flatMap(\.trajectories).filter { $0.id != 12 }.count == 1)
        check("the piece is consistent (\(m?.validate().first ?? "no problems"))", m?.validate().isEmpty == true)
        d.undo()
        check("Undo removes the model track (\(d.piece?.model?.instrumentation.count ?? 0) tracks, editing \(d.editingTrack + 1))",
              d.piece?.model?.instrumentation.count == 2 && d.editingTrack <= 1)
        d.redo()
        d.editingTrack = 2
        await d.save()
        let onDisk = (try? Data(contentsOf: item.url)).flatMap { try? JSONValue.parse($0) }.map { Piece.fromJSON($0) }
        check("after ⌘S the file has all three tracks (\(onDisk?.trackTitles ?? []))",
              onDisk?.instrumentation.count == 3 && onDisk?.trackTitles == ["", "Hand", "Model"] && onDisk?.validate().isEmpty == true)
        // The kept run names its track, and the track as added equals the saved file's track.
        if let runDir,
           let prov = (try? Data(contentsOf: runDir.appendingPathComponent("provenance.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
           let kept = (try? Data(contentsOf: runDir.appendingPathComponent("imported_track.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? NSArray,
           let file = (try? Data(contentsOf: item.url)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
           let grid = file["phraseGrid"] as? [Any], grid.count > 2 {
            check("the model track's run is kept as track 3, and matches the saved track (\(prov["kind"] ?? "-"))",
                  prov["track"] as? Int == 2 && prov["kind"] as? String == "track" && kept.isEqual(grid[2]))
        } else {
            check("the model track's run is kept with its track", false)
        }
    }

    /// See IDTAP_DOT_SWEEP.
    @MainActor static func dotSweep(doc: DocumentSession) {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        guard let model = doc.piece?.model else { log("sweep: no model"); exit(2) }
        // A sounding trajectory with sounding neighbours on both sides, inside its phrase.
        var targetID: String?
        outer: for (pi, phrase) in model.phraseGrid[0].enumerated() {
            let ts = phrase.trajectoryGrid[0]
            for i in ts.indices.dropFirst().dropLast() where ts[i].id != 12 && ts[i - 1].id != 12 && ts[i + 1].id != 12 && ts[i].durTot > 0.3 {
                targetID = ts[i].uniqueId; log("sweep: phrase \(pi) traj \(i) dur \(ts[i].durTot)"); break outer
            }
        }
        guard let tid = targetID else { log("sweep: no target"); exit(2) }
        let ids = model.instrumentation[0].possibleTrajectoryIDs
        // Magnet off: this measures whether each dot moves the curve, not where notes snap.
        doc.sargamMagnet = false
        var dead = 0, total = 0
        func points() -> [SIMDPoint] { doc.piece?.display.trajectories.first { $0.id == tid }?.points ?? [] }
        for shape in ids {
            doc.selectTrajectory(tid, extend: false); doc.editSelected()
            doc.retypeSelected(to: shape)
            doc.selectTrajectory(tid, extend: false); doc.editSelected()
            let handles = doc.dragHandles.filter { !$0.isOrientation }
            var line = "sweep: shape \(shape) (\(Trajectory.names[shape])) \(handles.count) dots:"
            for h in handles {
                let span = (handles.last!.time - handles.first!.time)
                for (name, dt, dlf) in [("up", 0.0, 0.08), ("down", 0.0, -0.08), ("left", -span * 0.1, 0.0), ("right", span * 0.1, 0.0)] {
                    doc.selectTrajectory(tid, extend: false); doc.editSelected()
                    let before = points()
                    doc.lastEditMessage = nil
                    doc.endHandleDrag(h, time: h.time + dt, logFreq: h.logFreq + dlf)
                    let after = points()
                    total += 1
                    let failed = doc.lastEditMessage?.hasPrefix("Move point:") == true
                    if after == before { dead += 1; line += " \(h.index)\(name)✗\(failed ? "(\(doc.lastEditMessage!))" : "")" }
                    if !failed { doc.undo() }
                }
            }
            log(line)
            doc.undo()   // the retype
        }
        log("sweep: \(dead) of \(total) drags changed nothing")
        exit(0)
    }

    #if os(macOS)
    // IDTAP_PHRASE_TEST=<piece json>: making phrases. Right-click on the ruler offers "New Phrase
    // Here", which adds a division; near a division it offers to remove it. In the Phrases tool a
    // click in the ruler's phrase row adds one, a click on a curve adds one (not a selection),
    // and a dashed guide follows the pointer. Exit 0 if every step held.
    @MainActor static func phraseTest(window: WindowModel, doc: DocumentSession) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("phrase: \(cond ? "ok  " : "FAIL") \(step)") }
        try? await Task.sleep(for: .milliseconds(800))
        guard let nsw = window.nsWindow, let content = nsw.contentView else { log("phrase: no window"); exit(2) }
        func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) } }
        guard let axis = all(IDTAPCanvas.TimeAxisView.self, in: content).first,
              let tv = all(IDTAPCanvas.TimelineView.self, in: content).first else { log("phrase: no axis or timeline"); exit(2) }
        func count() -> Int { doc.piece?.model?.phraseGrid[doc.editingTrack].count ?? 0 }
        func starts() -> [Double] { doc.piece?.model?.phraseGrid[doc.editingTrack].map { $0.startTime ?? 0 } ?? [] }
        let n0 = count()
        // A time in the middle of the longest visible phrase.
        let ss = starts() + [doc.piece?.duration ?? 0]
        let vis = doc.viewport
        let gaps = (0..<(ss.count - 1)).map { (ss[$0], min(ss[$0 + 1], vis.timeEnd)) }.filter { $0.1 > vis.timeStart }
        guard let widest = gaps.max(by: { ($0.1 - $0.0) < ($1.1 - $1.0) }) else { log("phrase: no phrase in view"); exit(2) }
        let t = (max(widest.0, vis.timeStart) + widest.1) / 2
        let x = vis.x(forTime: t, in: axis.bounds)
        let items = axis.contextMenuItems(at: CGPoint(x: x, y: axis.bounds.midY))
        log("phrase: menu \(items.map(\.title))")
        let add = items.first { $0.title.hasPrefix("New Phrase Here") }
        check("right-click on the ruler offers New Phrase Here", add?.isEnabled == true)
        add?.action()
        try? await Task.sleep(for: .milliseconds(400))
        check("it adds a phrase (\(n0) → \(count()))", count() == n0 + 1)
        let landed = starts().first { s0 in !ss.contains { abs($0 - s0) < 1e-6 } } ?? t
        check("the menu named where it landed (\(landed))", add?.title.contains(LCDDisplay.timeString(landed).dropLast(2)) == true)
        let near = axis.contextMenuItems(at: CGPoint(x: vis.x(forTime: landed, in: axis.bounds) + 2, y: axis.bounds.midY))
        let remove = near.first { $0.title.hasPrefix("Remove This Division") }
        check("near the new division the menu offers to remove it, and not to add one", remove != nil && near.first { $0.title.hasPrefix("New Phrase") }?.isEnabled == false)
        remove?.action()
        try? await Task.sleep(for: .milliseconds(400))
        check("removing joins them again (\(count()))", count() == n0)

        doc.editMode = .phraseDivisions
        try? await Task.sleep(for: .milliseconds(400))
        check("the Phrases tool lets clicks pass the curves", tv.placesTimes)
        if let row = axis.phraseRowRect {
            let p = axis.convert(CGPoint(x: x, y: row.midY), to: nil)
            if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: nsw.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                axis.mouseDown(with: e)
            }
            try? await Task.sleep(for: .milliseconds(400))
            check("a click in the phrase row adds a phrase (\(count()))", count() == n0 + 1)
            doc.undo()
            try? await Task.sleep(for: .milliseconds(400))
        } else { check("the ruler has a phrase row", false) }
        // A click right on a curve, away from any division.
        let divisionXs = starts().map { vis.x(forTime: $0, in: tv.bounds) }
        if let traj = doc.piece?.display.trajectories.first(where: { tr in
                   guard !tr.isSilent, let pt = tr.points.dropFirst(tr.points.count / 2).first, vis.containsTime(pt.t) else { return false }
                   let px = vis.x(forTime: pt.t, in: tv.bounds)
                   return divisionXs.allSatisfy { abs($0 - px) > 12 } }),
           let pt = traj.points.dropFirst(traj.points.count / 2).first {
            let point = CGPoint(x: vis.x(forTime: pt.t, in: tv.bounds), y: vis.y(forLogFreq: pt.lf, in: tv.bounds))
            let before = count()
            doc.selection = []
            tv.performClick(at: point)
            try? await Task.sleep(for: .milliseconds(400))
            check("a click on a curve adds a phrase (\(before) → \(count())) and selects nothing (\(doc.selection.count))", count() == before + 1 && doc.selection.isEmpty)
            // Somewhere between two divisions (over one the guide hides: a click there removes it).
            let xs = starts().map { vis.x(forTime: $0, in: tv.bounds) }.filter { $0 > 0 && $0 < tv.bounds.width }
            let gx = stride(from: CGFloat(20), to: tv.bounds.width - 20, by: 7).first { g in xs.allSatisfy { abs($0 - g) > 20 } } ?? 20
            tv.moveTimeGuide(to: CGPoint(x: gx, y: tv.bounds.midY))
            check("a dashed guide follows the pointer", tv.timeGuideShown)
            tv.moveTimeGuide(to: CGPoint(x: xs.first ?? 0, y: tv.bounds.midY))
            check("over a division it hides (a click there removes the division)", !tv.timeGuideShown)
            doc.undo()
        } else { check("found a curve to click", false) }
        doc.editMode = .select
        try? await Task.sleep(for: .milliseconds(300))
        tv.moveTimeGuide(to: CGPoint(x: 50, y: 50))
        check("no guide in the Select tool", !tv.timeGuideShown)
        exit(ok ? 0 : 1)
    }

    // IDTAP_DRAW_TEST=1 (issue #12): see the comment at its call. Its own function so the
    // launch closure stays within the type checker's budget.
    /// DRAW test: pull the next trajectory from a free end dot.
    @MainActor static func drawFromEndStep(doc: DocumentSession, mouse: (NSEvent.EventType, CGPoint) -> Void, pt: (Double, Double) -> CGPoint,
                                           sounding: () -> Int, check: (Bool, String) -> Void, n0: Int, t0: Double, t1: Double, lf: Double) async {
        let tm = (t0 + t1) / 2, top = lf + 0.2
        mouse(.leftMouseDown, pt(t0, lf)); mouse(.leftMouseUp, pt(t0, lf))
        mouse(.leftMouseDown, pt(tm, top)); mouse(.leftMouseUp, pt(tm, top))
        try? await Task.sleep(for: .milliseconds(300))
        let anchor = doc.drawAnchors.min { abs($0.t - tm) < abs($1.t - tm) }
        check(sounding() == n0 + 1 && anchor.map { abs($0.t - tm) < 0.01 } == true, "a drawn trajectory's end is a free end dot (\(doc.drawAnchors.count))")
        guard let a = anchor else { return }
        mouse(.leftMouseDown, pt(a.t, a.lf))
        for i in 1...12 {
            let u = Double(i) / 12
            mouse(.leftMouseDragged, pt(a.t + (t1 - a.t) * u, a.lf - 0.25 * u + 0.02 * sin(u * 9)))
        }
        mouse(.leftMouseUp, pt(t1, a.lf - 0.25))
        try? await Task.sleep(for: .milliseconds(300))
        let next = doc.selectedTrajectory
        let loc = next.flatMap { n in doc.piece?.model?.location(ofTrajectory: n.uniqueId) }
        let start = loc.flatMap { doc.piece?.model?.absoluteStart(of: $0) }
        check(sounding() == n0 + 2 && start.map { abs($0 - a.t) < 1e-6 } == true
              && next.map { abs($0.logFreqs[0] - a.lf) < 0.01 } == true,
              "dragging from it draws the next trajectory, starting on that dot (\(next.map { Trajectory.names[$0.id] } ?? "-"))")
        check(doc.undoTitle == "Undo Draw from an end", "one undo step (\(doc.undoTitle))")
        doc.undo(); doc.undo(); try? await Task.sleep(for: .milliseconds(200))
        check(sounding() == n0, "⌘Z twice takes both back")
    }

    /// IDTAP_ESCAPE_TEST=1 (#22): Escape leaves every mode for Select with nothing pending, by
    /// both ways a key press can take: the menu's key equivalent (sent to the main menu as the
    /// app does when frontmost) and the canvas's own keyDown. In a text field the first Escape
    /// cancels the edit and hands the keys back to the canvas; the second leaves the mode.
    @MainActor static func escapeTest(doc: DocumentSession) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("escape: \(cond ? "ok  " : "FAIL") \(step)") }
        try? await Task.sleep(for: .seconds(1))
        guard let nsw = NSApplication.shared.windows.first(where: { $0.contentView != nil }), let content = nsw.contentView,
              let p = doc.piece else { log("escape: no window or piece"); exit(2) }
        func find(_ v: NSView) -> IDTAPCanvas.TimelineView? {
            (v as? IDTAPCanvas.TimelineView) ?? v.subviews.lazy.compactMap(find).first
        }
        guard let canvas = find(content) else { log("escape: no canvas"); exit(2) }
        func escEvent() -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: nsw.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                             isARepeat: false, keyCode: 53)
        }
        /// The menu's path. The menu bar sends Escape to "Escape: Clear Selection, Back to Select"
        /// only while the app is in front (this check runs in the background, where the window
        /// is never key), so check that the item has the key, then run its action on this window.
        let menuHasEscape = !(NSApp.mainMenu.map { escItems($0, "") } ?? []).isEmpty
        func menuEscape() async -> Bool {
            TextFocus.escape(in: nsw) { doc.escapeKey() }
            try? await Task.sleep(for: .milliseconds(150))
            return menuHasEscape
        }
        /// The canvas's path: the key delivered to the focused canvas.
        func canvasEscape() async {
            nsw.makeFirstResponder(canvas); if let e = escEvent() { NSApp.sendEvent(e) }
            try? await Task.sleep(for: .milliseconds(150))
        }
        func escItems(_ m: NSMenu, _ path: String) -> [String] {
            m.items.flatMap { i -> [String] in
                (i.keyEquivalent == "\u{1b}" ? ["\(path)\(i.title) (mods \(i.keyEquivalentModifierMask.rawValue), enabled \(i.isEnabled))"] : [])
                    + (i.submenu.map { escItems($0, path + i.title + " ▸ ") } ?? [])
            }
        }
        log("escape: menu items on Escape: \(NSApp.mainMenu.map { escItems($0, "") } ?? []); window key \(nsw.isKeyWindow)")
        let t = p.duration * 0.37, lf = (p.pitchLimits.lowerBound + p.pitchLimits.upperBound) / 2
        func pendingDot() { doc.editMode = .draw; doc.drawStyle = .dots; doc.backgroundClick(time: t, logFreq: lf) }

        pendingDot()
        let had = doc.pendingPoints.count
        let viaMenu = await menuEscape()
        check("Draw, menu Escape: the dot is dropped and it's Select (menu took it \(viaMenu), \(had) → \(doc.pendingPoints.count) dots, \(doc.editMode.rawValue))",
              viaMenu && had == 1 && doc.pendingPoints.isEmpty && doc.editMode == .select)
        pendingDot()
        await canvasEscape()
        check("Draw, Escape on the canvas: the same (\(doc.pendingPoints.count) dots, \(doc.editMode.rawValue))",
              doc.pendingPoints.isEmpty && doc.editMode == .select)
        for mode in [DocumentSession.EditMode.phraseDivisions, .chikaris, .meter] {
            doc.editMode = mode
            let m = await menuEscape()
            check("\(mode.rawValue): Escape goes back to Select (menu \(m), \(doc.editMode.rawValue))", m && doc.editMode == .select)
        }
        if let first = p.display.trajectories.first(where: { !$0.isSilent }) {
            doc.selectTrajectory(first.id, extend: false)
            doc.editSelected()
            await canvasEscape()
            check("Select: Escape clears the selection and ends edit (\(doc.selection.count) selected, editing \(doc.editingTrajectoryID ?? "none"))",
                  doc.selection.isEmpty && doc.editingTrajectoryID == nil)
        }
        // A text field: the first Escape cancels and gives the keys back; the second leaves Draw.
        let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 200, height: 24))
        content.addSubview(field)
        pendingDot()
        nsw.makeFirstResponder(field)
        let inField = nsw.firstResponder is NSTextView
        _ = await menuEscape()
        check("in a text field, the first Escape leaves the field for the canvas and keeps Draw (field had focus \(inField), now \(type(of: nsw.firstResponder!)), \(doc.editMode.rawValue))",
              inField && nsw.firstResponder === canvas && doc.editMode == .draw)
        _ = await menuEscape()
        check("the second Escape leaves Draw and drops the dot (\(doc.pendingPoints.count) dots, \(doc.editMode.rawValue))",
              doc.pendingPoints.isEmpty && doc.editMode == .select)
        field.removeFromSuperview()
        exit(ok ? 0 : 1)
    }

    @MainActor static func drawTest(doc: DocumentSession) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        // The draw style is shared with the installed app: put it back however this ends.
        let savedStyle = UserDefaults.standard.string(forKey: DocumentSession.drawStyleKey)
        atexit_b {
            if let savedStyle { UserDefaults.standard.set(savedStyle, forKey: DocumentSession.drawStyleKey) }
            else { UserDefaults.standard.removeObject(forKey: DocumentSession.drawStyleKey) }
            UserDefaults.standard.synchronize()
        }

                #if canImport(AppKit)
                try? await Task.sleep(for: .seconds(1.2))
                guard let nsw = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = nsw.contentView,
                      let model = doc.piece?.model else { log("draw: no window or model"); exit(2) }
                func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                guard let tv = all(content).first(where: { $0 is IDTAPCanvas.TimelineView }) as? IDTAPCanvas.TimelineView else { log("draw: no timeline"); exit(2) }
                var ok = true
                func check(_ cond: Bool, _ what: String) { ok = ok && cond; log("draw: \(cond ? "ok  " : "FAIL") \(what)") }
                @MainActor func mouse(_ type: NSEvent.EventType, _ q: CGPoint, clicks: Int = 1) {
                    if let e = NSEvent.mouseEvent(with: type, location: tv.convert(q, to: nil), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsw.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) {
                        switch type {
                        case .leftMouseDown: tv.mouseDown(with: e)
                        case .leftMouseDragged: tv.mouseDragged(with: e)
                        default: tv.mouseUp(with: e)
                        }
                    }
                }
                @MainActor func pt(_ t: Double, _ lf: Double) -> CGPoint {
                    CGPoint(x: doc.viewport.x(forTime: t, in: tv.bounds), y: doc.viewport.y(forLogFreq: lf, in: tv.bounds))
                }
                @MainActor func sounding() -> Int { doc.piece?.model?.phraseGrid[0].flatMap(\.trajectories).filter { $0.id != 12 }.count ?? 0 }
                // A silence of at least 0.45 s on track 1, brought into view.
                var gap: (Double, Double)? = nil
                for ph in model.phraseGrid[0] {
                    for t in ph.trajectories where t.id == 12 && t.durTot >= 0.45 && gap == nil {
                        let a = (ph.startTime ?? 0) + (t.startTime ?? 0)
                        gap = (a, a + t.durTot)
                    }
                }
                guard let (g0, g1) = gap else { log("draw: no silence in the piece"); exit(2) }
                doc.viewport.timeStart = max(0, g0 - 1); doc.viewport.timeEnd = g1 + 1
                try? await Task.sleep(for: .milliseconds(400))
                log("draw: silence \(g0)–\(g1), view \(doc.viewport.timeStart)–\(doc.viewport.timeEnd)")
                let t0 = g0 + 0.08, t1 = min(g1 - 0.08, t0 + 1.0)
                let lf = (doc.viewport.logFreqMin + doc.viewport.logFreqMax) / 2
                doc.editMode = .draw
                doc.drawStyle = .dots
                doc.drawShapeID = 1
                let n0 = sounding()
                try? await Task.sleep(for: .milliseconds(300))
                mouse(.leftMouseDown, pt(t0, lf)); mouse(.leftMouseUp, pt(t0, lf)); try? await Task.sleep(for: .milliseconds(200))
                check(doc.pendingPoints.count == 1 && sounding() == n0, "Dots: a click places one dot (\(doc.pendingPoints.count))")
                check(doc.undoTitle == "Undo Dot", "Edit ▸ Undo names it (\(doc.undoTitle))")
                doc.undo()
                check(doc.pendingPoints.isEmpty, "⌘Z takes the dot back")
                doc.redo()
                check(doc.pendingPoints.count == 1, "⇧⌘Z puts it again")
                mouse(.leftMouseDown, pt(t1, lf + 0.3)); mouse(.leftMouseUp, pt(t1, lf + 0.3)); try? await Task.sleep(for: .milliseconds(300))
                let made = doc.selectedTrajectory
                check(doc.pendingPoints.isEmpty && sounding() == n0 + 1 && made?.id == 1, "the second dot makes a Bend (\(made.map { Trajectory.names[$0.id] } ?? "-"))")
                // Retyping in Draw: a shape picked right after drawing is for the next drawing;
                // once the trajectory is clicked, a pick changes it (one undo step).
                doc.pickShape(2)
                check(doc.selectedTrajectory?.id == 1 && doc.drawShapeID == 2, "a pick after drawing sets the next shape, not this one")
                let mid = pt((t0 + t1) / 2, lf + 0.15)
                mouse(.leftMouseDown, mid); mouse(.leftMouseUp, mid); try? await Task.sleep(for: .milliseconds(300))
                check(doc.shapePickRetypes && doc.selection == [made?.uniqueId ?? "-"], "clicking it selects it for retyping")
                doc.pickShape(3)
                check(doc.selectedTrajectory?.id == 3 && sounding() == n0 + 1, "Draw: a pick changes the clicked trajectory (\(doc.selectedTrajectory.map { Trajectory.names[$0.id] } ?? "-"))")
                doc.undo(); try? await Task.sleep(for: .milliseconds(200))
                check(doc.selectedTrajectory?.id == 1 || doc.piece?.model?.phraseGrid[0].flatMap(\.trajectories).contains { $0.uniqueId == made?.uniqueId && $0.id == 1 } == true, "⌘Z undoes the retype")
                doc.undo(); try? await Task.sleep(for: .milliseconds(200))
                check(sounding() == n0, "one ⌘Z takes the trajectory back")
                await drawFromEndStep(doc: doc, mouse: { mouse($0, $1) }, pt: pt, sounding: sounding, check: check, n0: n0, t0: t0, t1: t1, lf: lf)
                // Curve.
                doc.drawStyle = .curve
                doc.selection = []
                try? await Task.sleep(for: .milliseconds(300))
                mouse(.leftMouseDown, pt(t0, lf)); mouse(.leftMouseUp, pt(t0, lf)); try? await Task.sleep(for: .milliseconds(200))
                check(doc.pendingPoints.isEmpty && sounding() == n0, "Curve: a click draws nothing")
                mouse(.leftMouseDown, pt(t0, lf))
                for i in 1...40 {
                    let f = Double(i) / 40
                    mouse(.leftMouseDragged, pt(t0 + (t1 - t0) * f, lf + 0.25 * sin(f * 2 * .pi)))
                }
                mouse(.leftMouseUp, pt(t1, lf)); try? await Task.sleep(for: .milliseconds(400))
                let curve = doc.selectedTrajectory
                let curveID: Int = curve?.id ?? -1
                let curvePitches: Int = curve?.pitches.count ?? 0
                let curveMade: Bool = sounding() == n0 + 1 && curveID == 6 && (3...5).contains(curvePitches)
                check(curveMade, "a wavy drag makes a Simple Multiple (id \(curveID), \(curvePitches) pitches)")
                if let c = curve {
                    let hi = c.logFreqs.max() ?? 0, lo = c.logFreqs.min() ?? 0
                    check(hi > lf + 0.15 && lo < lf - 0.15, String(format: "it follows the line: %.2f…%.2f around %.2f", lo, hi, lf))
                }
                doc.undo(); try? await Task.sleep(for: .milliseconds(200))
                check(sounding() == n0, "one ⌘Z takes the curve back")
                mouse(.leftMouseDown, pt(t0, lf))
                for i in 1...20 { mouse(.leftMouseDragged, pt(t0 + (t1 - t0) * Double(i) / 20, lf)) }
                mouse(.leftMouseUp, pt(t1, lf)); try? await Task.sleep(for: .milliseconds(400))
                let levelID: Int = doc.selectedTrajectory?.id ?? -1
                check(levelID == 0, "a level drag makes a Fixed note (id \(levelID))")
                // Selected in Select, then into Draw: still the one a shape pick changes.
                let fixedID = doc.selection.first ?? "-"
                doc.editMode = .select; doc.selection = [fixedID]; doc.editMode = .draw
                check(doc.shapePickRetypes, "Select → Draw keeps the selected trajectory's shape in the bar")
                // Double-click in Select cuts it in two and edits the new dot.
                doc.editMode = .select; doc.selection = []
                try? await Task.sleep(for: .milliseconds(300))
                let n1 = sounding()
                let cutX = pt(t0 + (t1 - t0) * 0.5, lf)
                mouse(.leftMouseDown, cutX); mouse(.leftMouseUp, cutX); try? await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseDown, cutX, clicks: 2); mouse(.leftMouseUp, cutX, clicks: 2); try? await Task.sleep(for: .milliseconds(300))
                let n2: Int = sounding()
                let cutDot: Int = doc.selectedDot ?? -1
                let cutOK: Bool = n2 == n1 + 1 && doc.editingTrajectoryID == fixedID && cutDot == 1
                check(cutOK, "a double-click cuts it in two and edits the new dot (\(n1) → \(n2), dot \(cutDot))")
                doc.undo(); try? await Task.sleep(for: .milliseconds(200))
                check(sounding() == n1, "one ⌘Z joins it again")
                exit(ok ? 0 : 4)
                #endif
                }

    /// IDTAP_PITCH_NAMES for a snapshot: returns the stored choice to put back, or nil.
    @MainActor static func snapshotPitchNames(_ doc: DocumentSession, _ value: String?) -> PitchNotation? {
        guard let parts = value?.split(separator: ","), let sys = parts.first.flatMap({ PitchNotation.System(rawValue: String($0)) }) else { return nil }
        let saved = PitchNotation.stored
        let lang = parts.count > 1 ? PitchNotation.Language(rawValue: String(parts[1])) ?? .automatic : .automatic
        doc.pitchNotation = PitchNotation(system: sys, language: lang)
        return saved
    }

    /// IDTAP_HIGHLIGHT_AT=t for a snapshot: the playhead at t, highlighted as if playing (silent).
    @MainActor static func snapshotHighlight(_ doc: DocumentSession, _ value: String?) {
        guard let t = value.flatMap(Double.init) else { return }
        doc.highlightPreview = true
        doc.seek(to: t)
    }

    /// IDTAP_FORMANT_TEST=t0,t1,hz: on the editing (vocal) track, as the Formants panel does: the voice's own
    /// formants shown as joined trajectories; drag the end point of the F1 one at (t0+t1)/2 up 20%; draw a
    /// Fixed F2 at hz from t0 to t1; cut the dragged one in two; set the voice constants; undo and redo.
    @MainActor static func formantTest(_ doc: DocumentSession, _ spec: String) {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("formant: \(cond ? "ok  " : "FAIL") \(step)") }
        func joined(_ l: FormantLane) -> Bool {
            zip(l.trajectories, l.trajectories.dropFirst()).allSatisfy { a, b in a.isSilent || b.isSilent || abs(a.hz.last! - b.hz.first!) < 1e-6 }
        }
        // the three lanes have points at the same times
        func shared(_ ls: [FormantLane]) -> Bool {
            let p = ls.map(\.pointTimes)
            return p.allSatisfy { $0.count == p[0].count && zip($0, p[0]).allSatisfy { abs($0 - $1) <= 2 * FormantLane.sameTime } }
        }
        func commitLane(_ q: Int, _ l: FormantLane, label: String) {
            var ls = doc.formantLanes
            ls[q] = l
            doc.commitFormantLanes(ls, label: label)
        }
        let a = spec.split(separator: ",").compactMap { Double($0) }
        guard a.count == 3 else { log("formant: FAIL bad spec \(spec)"); return }
        let (t0, t1, hz) = (a[0], a[1], a[2]), mid = (t0 + t1) / 2
        check("a vocal track is being edited (\(doc.formantProblem ?? "-"))", doc.formantProblem == nil)
        check("nothing drawn yet", doc.formantTrack.isEmpty)
        let sung = doc.voiceFormants?.hz[0].filter { $0 > 0 }.count ?? 0
        check("the voice's own formants measured over the track: \(sung) sung frames", sung > 50)
        var shown = doc.formantLanes
        let fitted = shown.map { $0.trajectories.filter { !$0.isSilent }.count }
        check("shown as trajectories: \(fitted) per lane", fitted.allSatisfy { $0 > 0 })
        check("each lane joined end to start", shown.allSatisfy(joined))
        check("F1–F3 have their points at the same times (\(shown[0].pointTimes.count) points)", shared(shown))
        for (q, l) in shown.enumerated() {
            log("formant: F\(q + 1) " + zip(l.starts, l.trajectories).filter { !$0.1.isSilent }.prefix(14)
                .map { String(format: "%@%.2f+%.2f[%@]", $0.1.id == 0 ? "F" : "B", $0.0, $0.1.durTot, $0.1.hz.map { String(Int($0)) }.joined(separator: ">")) }.joined(separator: " "))
        }
        guard let (i, _) = shown[0].locate(mid), shown[0].trajectories[i].fromVoice else { check("a fitted F1 trajectory at \(mid) s", false); return }
        // drag its end point up 20%, as the panel's drag does
        let end = shown[0].trajectories[i].handleXs.count - 1
        let target = shown[0].trajectories[i].hz.last! * 1.2
        var e = shown[0]
        e.setHz(at: i, handle: end, target)
        commitLane(0, e, label: "Move formant point")
        let kept = doc.formantTrack.lanes[0].trajectories.filter { !$0.isSilent }
        check("kept in the file: \(kept.count) trajectories (the dragged one and its joined neighbour)", (1...4).contains(kept.count))
        check("saved among the file's keys", doc.piece?.model?.extra["formantTracks"] != nil)
        shown = doc.formantLanes
        check("still joined after the drag", shown.allSatisfy(joined))
        check("points still at the same times after the drag", shared(shown))
        let s1 = shown[0].starts[i] + shown[0].trajectories[i].durTot
        check(String(format: "the moved point is at %.0f Hz", target), abs((shown[0].trajectories[i].hz.last ?? 0) - target) < 0.01)
        // the voice is given it, and sings it times the tract scale
        let part = doc.piece?.score.tracks[doc.editingTrack].vocal
        let k = Int((s1 * VocalPart.frameRate).rounded()) - 1
        let want = shown[0].value(at: Double(k) / VocalPart.frameRate) ?? 0
        check(String(format: "the voice is given %.0f Hz at %.2f s", want, Double(k) / 100), abs((part?.formants?[0][k] ?? 0) - want) < 0.5)
        if let part {
            let clip = part.clip(from: s1 - 0.5, to: s1 + 0.5)
            if var r = doc.vocalBaseRows(clip.withoutFormantEdits(), track: doc.editingTrack) {
                let scale = doc.voice(forTrack: doc.editingTrack).tractScale
                VocalFormants.apply(clip, rows: &r.rows, frames: r.frames, tractScale: scale)
                let m = k - Int(((part.clipOrigin(from: s1 - 0.5)) * VocalPart.frameRate).rounded())
                let f = VocalFormants.formants(rows: r.rows, frames: r.frames)
                check(String(format: "sung F1 %.1f Hz (shown %.1f × tract scale %.2f)", f[0][m], want, scale),
                      abs(f[0][m] - want * scale) < 0.5)
            } else { check("measure the voice", false) }
        }
        // draw a Fixed F2 into what is kept, as the panel's Draw does
        var f2 = doc.formantTrack.lanes[1]
        do { try f2.insert(FormantTrajectory(id: 0, hz: [hz], durTot: t1 - t0), at: t0, attach: 0.02) } catch { check("draw: \(error)", false) }
        commitLane(1, f2, label: "Draw formant trajectory")
        shown = doc.formantLanes
        check("F2 drawn", shown[1].value(at: mid).map { abs($0 - hz) < 0.01 } ?? false)
        check("F2 joined to the voice's own either side", joined(shown[1]))
        let f2s = shown[1].locate(mid).map { $0.start } ?? t0, f2e = f2s + (shown[1].locate(mid).map { shown[1].trajectories[$0.index].durTot } ?? 0)
        check(String(format: "F1 and F3 have points where F2's starts and ends (%.2f, %.2f s)", f2s, f2e),
              [0, 2].allSatisfy { shown[$0].handle(at: f2s) != nil && shown[$0].handle(at: f2e) != nil } && shared(shown))
        check("F3 untouched", doc.formantTrack.lanes[2].trajectories.allSatisfy(\.isSilent))
        // cut the dragged F1 trajectory in two
        let n0 = shown[0].trajectories.count
        var c = shown[0]
        // (F1 was cut where F2 starts: find the dragged one by time)
        guard let (ci, cs) = c.locate(s1 - 0.01) else { check("the dragged F1 trajectory", false); return }
        let cutAt = cs + c.trajectories[ci].durTot / 2
        check(String(format: "cut in two at %.3f s", cutAt), c.cut(at: ci, time: cutAt) != nil)
        commitLane(0, c, label: "Cut formant trajectory")
        shown = doc.formantLanes
        check("one more trajectory, still joined", shown[0].trajectories.count >= n0 && joined(shown[0]))
        check("F2 and F3 have a point at the cut", shown[1].handle(at: cutAt) != nil && shown[2].handle(at: cutAt) != nil && shared(shown))
        // move that point later in time, as the panel's drag does: it moves in all three lanes
        var m = shown
        let movedTo = FormantTrack.movePoint(&m, at: cutAt, to: cutAt + 0.03, edited: 0)
        doc.commitFormantLanes(m, label: "Move formant point")
        shown = doc.formantLanes
        check(String(format: "the point moved %.3f s → %.3f s in F1, F2 and F3", cutAt, movedTo),
              movedTo - cutAt > 0.005 && (0..<3).allSatisfy { shown[$0].handle(at: movedTo) != nil && shown[$0].handle(at: cutAt) == nil } && shared(shown))
        check("F3 still the voice's own (fitted again around the point)", doc.formantTrack.lanes[2].trajectories.allSatisfy(\.isSilent))
        // the voice constants
        var v = doc.formantTrack
        v.voice = FileVoice(openPhase: 0.6, tiltDb: 4, tractScale: 1.15, bandwidthScale: 1.3)
        doc.setFormantTrack(v, label: "Voice constants")
        check("the track sings in the file's voice", doc.voice(forTrack: doc.editingTrack) == VocalVoice(openPhase: 0.6, tiltDb: 4, tractScale: 1.15, bandwidthScale: 1.3))
        doc.undo()
        check("undo: the preset's voice", doc.voice(forTrack: doc.editingTrack) == doc.presetVoice)
        doc.undo(); doc.undo(); doc.undo()
        check("undo: F2 back to the voice's own", doc.formantTrack.lanes[1].trajectories.allSatisfy(\.isSilent))
        doc.undo()
        check("undo: nothing drawn", doc.formantTrack.isEmpty && doc.piece?.score.tracks[doc.editingTrack].vocal?.formants == nil)
        doc.redo(); doc.redo()
        check("redo: drawn again", !doc.formantTrack.isEmpty)
        doc.auditionFormants(from: t0, to: t1)
        log("formant: \(ok ? "PASS" : "FAILED")")
    }

    @MainActor static func consonantTest(_ doc: DocumentSession, _ dir: String) {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        var ok = true
        func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("consonant: \(cond ? "ok  " : "FAIL") \(step)") }
        let ft = doc.formantTrack
        let drawn = ft.consonant.map { $0.trajectories.filter { !$0.isSilent }.count }
        check("consonant lanes read: \(drawn) (AV NC AF FC SP), \(ft.events.count) events", drawn[0] > 0 && !ft.events.isEmpty)
        let json = doc.piece?.model.map { String(decoding: Data($0.toJSON().serialized().utf8), as: UTF8.self) } ?? ""
        check("kept when the file is written again", json.contains("\"AV\"") && json.contains("\"events\""))
        guard let part = doc.piece?.score.tracks[safe: doc.editingTrack]?.vocal, let c = part.consonants else {
            check("the voice is given the lanes", false); log("consonant: FAILED"); return
        }
        check("the voice is given the lanes and \(part.events?.count ?? 0) events", c.count == 5 && part.events?.count == ft.events.count)
        guard var r = doc.vocalBaseRows(part.withoutFormantEdits(), track: doc.editingTrack) else { check("rows", false); return }
        let base = r.rows
        let scale = doc.voice(forTrack: doc.editingTrack).tractScale
        VocalFormants.apply(part, rows: &r.rows, frames: r.frames, tractScale: scale)
        let n = r.frames
        func row(_ i: Int, _ k: Int) -> Double { r.rows[i * n + k] }
        func bands(_ k: Int) -> [Double] { (0..<40).map { row(27 + $0, k) } }
        // every frame with AV drawn has its voicing
        let avFrames = (0..<min(n, c[0].count)).filter { c[0][$0] >= 0 }
        check("voicing follows AV on \(avFrames.count) frames",
              avFrames.allSatisfy { k in part.events?.contains { e in e.kind != .burst ? (Double(k) / 100 >= e.t - 0.005 && Double(k) / 100 < e.t + e.length) : abs(Double(k) / 100 - e.t) < 0.006 } == true
                || abs(row(14, k) - VocalFormants.db(c[0][k])) < 1e-9 })
        // noise where AF is drawn, peaking near FC
        let afFrames = (0..<min(n, c[2].count)).filter { c[2][$0] > 0.5 && c[3][$0] > 0 }
        if let k = afFrames.first(where: { k in !(part.events ?? []).contains { abs(Double(k) / 100 - $0.t) < 0.06 } }) {
            let b = bands(k), peak = b.indices.max { b[$0] < b[$1] }!
            check(String(format: "noise at %.2f s peaks at %.0f Hz (FC %.0f), loudness %.2f", Double(k) / 100, VocalFormants.bandCentres[peak], c[3][k], row(1, k)),
                  abs(log2(VocalFormants.bandCentres[peak] / c[3][k])) < 0.3 && row(1, k) > 0)
        } else { check("an AF frame away from events", false) }
        for e in ft.events {
            let k = Int((e.t * 100).rounded())
            guard k >= 0, k < n else { continue }
            switch e.kind {
            case .closure: check(String(format: "closure at %.3f s: silent", e.t), row(14, k) == -99 && bands(k).allSatisfy { $0 == 0 })
            case .burst: check(String(format: "burst at %.3f s: noise %.2f", e.t, bands(k).max()!), row(14, k) == -99 && bands(k).max()! > 0)
            case .vot: check(String(format: "voice-onset delay at %.3f s: aspiration %.2f", e.t, bands(k).max()!), row(14, k) == -99 && bands(k).max()! > 0)
            }
        }
        let nasal = (0..<min(n, c[1].count)).filter { c[1][$0] > 0.9 }
        check("nasality moves the zero (\(nasal.count) frames)", !nasal.isEmpty && nasal.allSatisfy { row(17, $0) > 800 && row(15, $0) == 270 })
        check("the rows changed", r.rows != base)
        // sung, with and without
        func wav(_ x: [Float], _ rate: Double, _ name: String) {
            var d = Data()
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            let peak = max(x.map { abs($0) }.max() ?? 1, 1e-6)
            d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + x.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
            u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
            d.append(contentsOf: Array("data".utf8)); u32(UInt32(x.count * 2))
            for v in x { u16(UInt16(bitPattern: Int16(max(-1, min(1, v / peak * 0.9)) * 32767))) }
            try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        let dur = Double(part.f0.count) / 100
        if let a = doc.renderVocal(part.clip(from: 0, to: min(dur, 12)), track: doc.editingTrack),
           let b = doc.renderVocal(part.clip(from: 0, to: min(dur, 12)).withConsonantEditsRemoved(), track: doc.editingTrack) {
            wav(a.samples, a.rate, "with_consonants.wav"); wav(b.samples, b.rate, "without_consonants.wav")
            check("sung with and without them (\(a.samples.count) samples): they differ", !a.samples.isEmpty && a.samples != b.samples)
        } else { check("sung", false) }
        log("consonant: \(ok ? "PASS" : "FAILED")")
    }

    /// IDTAP_SELECT_AT=t: select the trajectory sounding at t (how a selection looks).
    @MainActor static func snapshotSelect(_ doc: DocumentSession, _ value: String?) {
        guard let t = value.flatMap(Double.init), let d = doc.piece?.display else { return }
        let hit = d.trajectories.first { tr in
            guard !tr.isSilent, let a = tr.points.first?.t, let b = tr.points.last?.t else { return false }
            return a <= t && t < b
        }
        if let hit { doc.selectTrajectory(hit.id, extend: false) }
    }

    // IDTAP_NUMBER_TEST: the shape card's number boxes. A trajectory
    // made a vibrato shows Rate / Extent / Offset boxes; scrolling over Rate steps it (Shift ×10),
    // typing a value and pressing Return sets it (clamped), ↑ while typing steps it; a sloped
    // shape's Slope box does the same. Also: the hover tooltips over the AppKit areas are
    // there and take no clicks. Exit 0 if every step held.
    @MainActor static func numberTest(window: WindowModel, doc: DocumentSession, firstID: String) async {
        func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
                var ok = true
                @MainActor func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("num: \(cond ? "ok  " : "FAIL") \(step)") }
                // The number boxes are in the shape card beside the selected trajectory (#12).
                doc.editMode = .select
                doc.selectTrajectory(firstID, extend: false)
                doc.retypeSelected(to: 13)
                try? await Task.sleep(for: .milliseconds(1200))
                guard let nsw = window.nsWindow, let content = nsw.contentView else { log("num: no window"); exit(2) }
                func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) } }
                // Top to bottom: Rate, Extent, Offset.
                log("num: selected=\(doc.selection.count) traj id=\(doc.selectedTrajectory?.id ?? -1) lastEdit=\(doc.lastEditMessage ?? "-") editable=\(doc.isEditable)")
                var fields = all(ScrollableNumberField.self, in: content).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
                check("vibrato shows its number boxes (\(fields.map(\.stringValue)))", fields.count >= 3)
                guard let rate = fields.first else { exit(1) }
                let r0 = doc.selectedTrajectory?.vibObj.rate ?? 0
                func wheel(_ dy: Int32, precise: Bool, shift: Bool = false) -> NSEvent {
                    let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
                    if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
                    if shift { cg.flags = .maskShift }
                    return NSEvent(cgEvent: cg)!
                }
                // Normalise for the Mac's natural-scrolling setting the way the field does.
                let probe = wheel(1, precise: false)
                let up: Int32 = probe.isDirectionInvertedFromDevice ? -1 : 1
                rate.scrollWheel(with: wheel(up, precise: false))
                try? await Task.sleep(for: .milliseconds(300))
                let r1 = doc.selectedTrajectory?.vibObj.rate ?? 0
                check("one wheel notch up: rate \(r0) → \(r1) (+0.1)", abs(r1 - (r0 + 0.1)) < 1e-6)
                rate.scrollWheel(with: wheel(up, precise: false, shift: true))
                try? await Task.sleep(for: .milliseconds(300))
                let r2 = doc.selectedTrajectory?.vibObj.rate ?? 0
                check("Shift + notch: rate \(r1) → \(r2) (+1.0)", abs(r2 - (r1 + 1)) < 1e-6)
                for _ in 0..<5 { rate.scrollWheel(with: wheel(-up * 12, precise: true)); try? await Task.sleep(for: .milliseconds(20)) }
                try? await Task.sleep(for: .milliseconds(300))
                let r3 = doc.selectedTrajectory?.vibObj.rate ?? 0
                check("a trackpad swipe down runs through values fast: \(r2) → \(r3) (−1.0)", abs(r3 - (r2 - 1)) < 1e-6)
                check("the box shows it (\(rate.stringValue))", rate.stringValue == String(format: "%.1f", r3))
                // Type a value.
                nsw.makeFirstResponder(rate)
                rate.currentEditor()?.string = "7.5"
                rate.sendAction(rate.action, to: rate.target)
                try? await Task.sleep(for: .milliseconds(300))
                check("typing 7.5 + Return sets the rate (\(doc.selectedTrajectory?.vibObj.rate ?? -1))", abs((doc.selectedTrajectory?.vibObj.rate ?? 0) - 7.5) < 1e-6)
                rate.currentEditor()?.string = "99"
                rate.sendAction(rate.action, to: rate.target)
                try? await Task.sleep(for: .milliseconds(300))
                check("typing 99 clamps to 12 (\(doc.selectedTrajectory?.vibObj.rate ?? -1), shows \(rate.stringValue))",
                      abs((doc.selectedTrajectory?.vibObj.rate ?? 0) - 12) < 1e-6 && rate.stringValue == "12.0")
                rate.currentEditor()?.string = "abc"
                rate.sendAction(rate.action, to: rate.target)
                try? await Task.sleep(for: .milliseconds(300))
                check("typing nonsense changes nothing and shows the value again (\(rate.stringValue))",
                      abs((doc.selectedTrajectory?.vibObj.rate ?? 0) - 12) < 1e-6 && rate.stringValue == "12.0")
                rate.currentEditor()?.string = "6"
                rate.sendAction(rate.action, to: rate.target)
                if let tv = rate.currentEditor() as? NSTextView { rate.delegate?.control?(rate, textView: tv, doCommandBy: #selector(NSResponder.moveUp(_:))) }
                try? await Task.sleep(for: .milliseconds(300))
                check("↑ while typing steps it: 6 → \(doc.selectedTrajectory?.vibObj.rate ?? -1)", abs((doc.selectedTrajectory?.vibObj.rate ?? 0) - 6.1) < 1e-6)
                // Extent (cents), the second box.
                fields = all(ScrollableNumberField.self, in: content).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
                if fields.count >= 2 {
                    let e0 = (doc.selectedTrajectory?.vibObj.extentStart ?? 0) * 1200
                    fields[1].scrollWheel(with: wheel(up, precise: false, shift: true))
                    try? await Task.sleep(for: .milliseconds(300))
                    let e1 = (doc.selectedTrajectory?.vibObj.extentStart ?? 0) * 1200
                    check("Shift + notch on Extent: \(Int(e0.rounded())) → \(Int(e1.rounded())) c (+10)", abs(e1 - (e0 + 10)) < 0.01)
                }
                // Slope: a sloped shape.
                nsw.makeFirstResponder(nil)
                if let sloped = (0..<14).first(where: { id in doc.retypeSelected(to: id); return doc.selectedTrajectory?.sloped == true }) {
                    try? await Task.sleep(for: .milliseconds(800))
                    let boxes = all(ScrollableNumberField.self, in: content)
                    check("a sloped shape (id \(sloped)) shows one Slope box (\(boxes.map(\.stringValue)))", boxes.count == 1)
                    if let box = boxes.first {
                        let s0 = doc.selectedTrajectory?.slope ?? 0
                        box.scrollWheel(with: wheel(up, precise: false))
                        try? await Task.sleep(for: .milliseconds(300))
                        let s1 = doc.selectedTrajectory?.slope ?? 0
                        check("one notch up: slope \(s0) → \(s1)", abs(s1 - ((s0 + 0.1) / 0.1).rounded() * 0.1) < 1e-6 && s1 > s0)
                        nsw.makeFirstResponder(box)
                        box.currentEditor()?.string = "3.25"
                        box.sendAction(box.action, to: box.target)
                        try? await Task.sleep(for: .milliseconds(300))
                        check("typing 3.25 sets the slope (\(doc.selectedTrajectory?.slope ?? -1), shows \(box.stringValue))", abs((doc.selectedTrajectory?.slope ?? 0) - 3.25) < 1e-6 && box.stringValue == "3.25")
                    }
                } else { check("found a sloped shape", false) }
                // Tooltips over the AppKit areas and over every bar button.
                // Only the ones on screen: the editor bar keeps its narrower rows laid out off-window.
                let tips = all(ToolTipView.self, in: content).filter { content.bounds.intersects($0.convert($0.bounds, to: content)) }
                check("hover tooltips over the timeline, pitch bar and overview (\(tips.count))", tips.count >= 3 && tips.allSatisfy { ($0.toolTip ?? "").count >= 4 && $0.bounds.width > 3 && $0.bounds.height > 3 })
                for t in tips where !(((t.toolTip ?? "").count >= 4 && t.bounds.width > 3 && t.bounds.height > 3)) { log("num:   bad tip \(t.toolTip ?? "nil") \(t.bounds)") }
                let tipTexts = tips.compactMap(\.toolTip)
                let wanted = ["Play / pause", "Snap is", "Time zoom", "Pitch zoom", "Joined:", "Select:", "Position."]
                check("bar buttons carry tooltips (\(wanted.filter { w in !tipTexts.contains { $0.contains(w) } }) missing)",
                      wanted.allSatisfy { w in tipTexts.contains { $0.contains(w) } })
                let clickThrough = tips.allSatisfy { t in
                    let p = t.convert(CGPoint(x: t.bounds.midX, y: t.bounds.midY), to: nil)
                    let hit = content.hitTest(content.convert(p, from: nil))
                    return hit != nil && !(hit is ToolTipView)
                }
                check("they take no clicks (the area underneath gets them)", clickThrough)
                check("no ? toolbar button any more", !(nsw.toolbar?.items.contains { $0.label == "Instructions" } ?? false))
                exit(ok ? 0 : 1)
    }
    #endif

    #if os(macOS)
    /// Click a button of the prompt sheet on `nsWindow` the way a mouse does (performClick on
    /// the real NSButton), so the scripted checks go through SwiftUI's own alert handling.
    /// Waits up to 2 s for the sheet; false if the sheet or the button never appeared.
    @MainActor static func clickPromptButton(_ title: String, on nsWindow: NSWindow?) async -> Bool {
        func button(in v: NSView) -> NSButton? {
            if let b = v as? NSButton, b.title == title { return b }
            for sub in v.subviews { if let f = button(in: sub) { return f } }
            return nil
        }
        for _ in 0..<80 {
            if let sheet = nsWindow?.attachedSheet, let content = sheet.contentView, let b = button(in: content) {
                b.performClick(nil)
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }
    #endif
    #endif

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
            // Shell verification controls, via environment (AppKit parses argv itself and swallows
            // some flag combinations): IDTAP_DEMO=1 | IDTAP_PIECE=path, IDTAP_PLAY=1,
            // IDTAP_SPEED=0.5, IDTAP_RECORDING=path, IDTAP_EXIT_AFTER=seconds, IDTAP_RENDER=out.wav.
            let env = ProcessInfo.processInfo.environment
            func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
            // These checks trash rows, write labels and import files: never in the real library.
            if env.keys.contains(where: { $0.hasPrefix("IDTAP_") && ($0.hasSuffix("_TEST") || $0 == "IDTAP_DOT_SWEEP") }),
               env["IDTAP_LOCAL_LIBRARY_DIR"] == nil {
                log("IDTAP_*_TEST checks change the library they run in: set IDTAP_LOCAL_LIBRARY_DIR to a scratch folder.")
                exit(2)
            }
            if let out = env["IDTAP_RENDER"] {
                DemoRender.write(to: URL(fileURLWithPath: out), seconds: 24)
                exit(0)
            }
            // IDTAP_LIBRARY_DELETE_TEST=1 (with IDTAP_LOCAL_LIBRARY_DIR=<scratch folder holding at
            // least two transcription files>): on the "On this Mac" tab, a click highlights a row
            // (and opens nothing); the right-click menu of that row offers Move to Trash…, which
            // asks and then trashes that file only; ⌫ on the next highlighted row does the same.
            // IDTAP_DELETE_SNAPSHOT=<png> pictures the highlighted row. Exit 0 if every step held.
            #if canImport(AppKit)
            if env["IDTAP_LIBRARY_DELETE_TEST"] != nil {
                var ok = true
                @MainActor func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("del: \(cond ? "ok  " : "FAIL") \(step)") }
                app.librarySource = .local
                app.local.reload()
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .seconds(2))
                guard let nsw = window.nsWindow, let content = nsw.contentView else { log("del: no window"); exit(2) }
                func table(_ v: NSView) -> NSTableView? {
                    if let t = v as? NSTableView { return t }
                    for sub in v.subviews { if let t = table(sub) { return t } }
                    return nil
                }
                guard let tv = table(content) else { log("del: no table"); exit(2) }
                let startCount = app.local.items.count
                check("starts with \(startCount) files (need 2+)", startCount >= 2 && tv.numberOfRows == startCount)
                func event(_ type: NSEvent.EventType, row: Int) -> NSEvent? {
                    let r = tv.rect(ofRow: row)
                    let p = tv.convert(CGPoint(x: r.minX + 40, y: r.midY), to: nil)
                    return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: nsw.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                              pressure: type == .leftMouseUp ? 0 : 1)
                }
                // A click as the table gets it (its mouseDown tracks until the queued mouseUp), so
                // the check does not depend on the app being frontmost.
                func clickRow(_ row: Int) {
                    guard let d = event(.leftMouseDown, row: row), let u = event(.leftMouseUp, row: row) else { return }
                    nsw.makeFirstResponder(tv)
                    NSApp.postEvent(u, atStart: false)
                    tv.mouseDown(with: d)
                }
                // 1. A click highlights the row and opens nothing.
                clickRow(0)
                try? await Task.sleep(for: .milliseconds(800))
                check("a click highlights row 0 (selected row \(tv.selectedRow))", tv.selectedRow == 0)
                check("a click opens nothing", window.document == nil)
                if let out = env["IDTAP_DELETE_SNAPSHOT"], let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                // 2. Right-click on that row: the menu offers Move to Trash…, which asks first.
                guard let rd = event(.rightMouseDown, row: 0), let menu = tv.menu(for: rd) else { check("right-click gives a menu", false); exit(1) }
                menu.delegate?.menuNeedsUpdate?(menu)
                try? await Task.sleep(for: .milliseconds(300))
                let titles = menu.items.map(\.title).filter { !$0.isEmpty }
                log("del: menu: \(titles)")
                check("the row menu has Move to Trash…", titles.contains("Move to Trash…"))
                check("and Transcription Info… (#18)", titles.contains("Transcription Info…"))
                let before = Set(app.local.items.map(\.url.lastPathComponent))
                if let i = menu.items.firstIndex(where: { $0.title == "Move to Trash…" }) { menu.performActionForItem(at: i) }
                check("it asks first (clicked Move to Trash on the prompt)", await RootView.clickPromptButton("Move to Trash", on: nsw))
                try? await Task.sleep(for: .milliseconds(800))
                let after = Set(app.local.items.map(\.url.lastPathComponent))
                check("exactly one file went to the Trash (\(before.subtracting(after)))", after.count == startCount - 1 && after.isSubset(of: before))
                // 3. Click the next row, press ⌫, confirm.
                clickRow(0)
                try? await Task.sleep(for: .milliseconds(600))
                check("the next row highlights", tv.selectedRow == 0)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: nsw.windowNumber, context: nil, characters: "\u{7f}",
                                                charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51) { NSApp.sendEvent(e) }
                }
                check("⌫ asks first (clicked Move to Trash on the prompt)", await RootView.clickPromptButton("Move to Trash", on: nsw))
                try? await Task.sleep(for: .milliseconds(800))
                check("⌫ trashed one more (\(app.local.items.count) left)", app.local.items.count == startCount - 2)
                exit(ok ? 0 : 1)
            }
            #endif
            // IDTAP_LIBRARY_SNAPSHOT=<png>: picture the library window (IDTAP_LIBRARY_SOURCE=local
            // for the "On this Mac" tab, IDTAP_LIBRARY_KIND=recordings for the Recordings half) and exit.
            #if canImport(AppKit)
            if let out = env["IDTAP_LIBRARY_SNAPSHOT"] {
                if env["IDTAP_LIBRARY_SOURCE"] == "local" { app.librarySource = .local }
                if env["IDTAP_LIBRARY_KIND"] == "recordings" { app.libraryKind = .recordings }
                try? await Task.sleep(for: .seconds(env["IDTAP_LIBRARY_KIND"] == "recordings" ? 5 : 2))
                guard let view = window.nsWindow?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { log("snapshot: no window"); exit(2) }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                log("snapshot: wrote \(out)")
                exit(0)
            }
            #endif
            var summary = DemoPiece.summary
            if env["IDTAP_LIST"] != nil || env["IDTAP_OPEN"] != nil {
                // Use the stored session: list the library, optionally open one by id and report.
                await app.restoreSession()
                guard app.user != nil else { log("demo: not signed in"); exit(2) }
                await app.refreshLibrary()
                if env["IDTAP_LIST"] != nil {
                    for t in app.library.prefix(400) { log("list: \(t.id)  \(t.title)  [\(t.instrumentation.joined(separator: ","))] audio=\(t.audioID ?? "-") edit=\(t.canEdit)") }
                    exit(0)
                }
                guard let id = env["IDTAP_OPEN"], let s = app.library.first(where: { $0.id == id }) else { log("demo: id not in library"); exit(2) }
                summary = s
            } else if let path = env["IDTAP_PIECE"] {
                // A raw transcription document, or a contract fixture wrapping one in `pieceJson`.
                let url = URL(fileURLWithPath: path)
                guard var data = try? Data(contentsOf: url) else { log("demo: cannot read \(url.path)"); exit(2) }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let inner = obj["pieceJson"], let unwrapped = try? JSONSerialization.data(withJSONObject: inner) {
                    data = unwrapped
                }
                let id = "local:" + url.lastPathComponent
                (app.client as? DemoAwareClient)?.localDocuments[id] = data
                // A real document names its recording and raga; the media and rule routes are
                // public, so the normal open path fetches them without a sign-in.
                let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let audioID = env["IDTAP_NO_MEDIA"] == nil ? doc?["audioID"] as? String : nil
                let ragaName = (doc?["raga"] as? [String: Any])?["name"] as? String
                summary = TranscriptionSummary(id: id, title: (doc?["title"] as? String) ?? url.lastPathComponent,
                                               audioID: audioID, instrumentation: [],
                                               ragaName: ragaName, userID: nil, dateModified: nil, canEdit: false)
            } else if env["IDTAP_DEMO"] == nil && env["IDTAP_OPEN"] == nil { return }
            log("demo: opening \(summary.title)")
            await window.open(summary)
            guard let doc = window.document else { log("demo: open failed: \(window.lastError ?? "?")"); exit(2) }
            log("demo: status=\(doc.status) ready=\(doc.isReady)")
            if let p = doc.piece, let m = p.model {
                let counts = m.phraseGrid.enumerated().map { t, phrases in "track\(t): \(phrases.count) phrases, \(phrases.reduce(0) { $0 + $1.trajectoryGrid[0].count }) trajs on string 0" }
                log("demo: model \(counts.joined(separator: "; ")); durTot=\(m.durTot ?? -1) raga=\(m.raga.name) fund=\(m.raga.fundamental) excerpt=\(String(describing: m.excerptRange))")
                let pts = p.display.trajectories.filter { !$0.isSilent }.prefix(3).map { "\($0.id.prefix(6)) \($0.points.count)pts t=\($0.points.first?.t ?? -1)..\($0.points.last?.t ?? -1) lf=\($0.points.first?.lf ?? -1)" }
                log("demo: first display trajs: \(pts)")
                let vp: Viewport = doc.viewport
                let spec: String = doc.spectrogram.map { (sp) -> String in "\(sp.rows)x\(sp.cols) dur \(sp.duration)" } ?? "none"
                let chunks: Int = doc.melograph?.chunks.count ?? -1
                log("demo: viewport \(vp.timeStart)-\(vp.timeEnd) lf \(vp.logFreqMin)-\(vp.logFreqMax); spectrogram=\(spec) melograph chunks=\(chunks)")
            }
            if let p = doc.piece {
                log("demo: piece '\(p.title)' dur=\(p.duration) fund=\(p.fundamental) tracks=\(p.tracks.map { $0.name }) trajs=\(p.display.trajectories.count) markers=\(p.display.markers.count) segments=\(p.score.tracks.map { $0.strings.map { $0.segments.count } }) pulses=\(p.score.meterPulses.count) tuning=\(p.score.tuningTones.map { $0.label })")
            }
            if let rec = env["IDTAP_RECORDING"] {
                do {
                    try await doc.attachRecording(url: URL(fileURLWithPath: rec))
                    log("demo: recording attached, \(doc.recordingDuration ?? -1) s")
                } catch { log("demo: recording failed: \(error)") }
            }
            #if canImport(AppKit)
            // IDTAP_NUMBER_TEST=<transcription JSON> with IDTAP_LOCAL_LIBRARY_DIR=<scratch folder>:
            // imported as a file on this Mac, which opens editable.
            // IDTAP_NEW_TEST=<audio file> (+ IDTAP_LOCAL_LIBRARY_DIR=<scratch folder>): see newTranscriptionTest.
            if let audio = env["IDTAP_NEW_TEST"] {
                await Self.newTranscriptionTest(app: app, window: window, audio: URL(fileURLWithPath: audio))
            }
            if let piece = env["IDTAP_LOCAL_MEDIA_TEST"], let audio = env["IDTAP_LOCAL_MEDIA_AUDIO"] {
                await Self.localMediaTest(app: app, window: window, piece: URL(fileURLWithPath: piece), audio: URL(fileURLWithPath: audio))
            }
            if env["IDTAP_SERVER_REC_TEST"] != nil { await Self.serverRecordingTest(app: app, window: window) }
            if let piece = env["IDTAP_VOICE_TEST"], let audio = env["IDTAP_VOICE_AUDIO"] {
                await Self.voiceTest(app: app, window: window, piece: URL(fileURLWithPath: piece), audio: URL(fileURLWithPath: audio))
            }
            // IDTAP_TRANSCRIBE_TEST=<vocal audio> (+ IDTAP_LOCAL_LIBRARY_DIR, IDTAP_MODEL_HOME): see transcribeTest.
            if let audio = env["IDTAP_TRANSCRIBE_TEST"] {
                await Self.transcribeTest(app: app, window: window, audio: URL(fileURLWithPath: audio))
            }
            // IDTAP_DOT_SWEEP=<transcription JSON> (+ IDTAP_LOCAL_LIBRARY_DIR): for every shape, drag
            // every dot of one trajectory up, down, left and right through the document's own
            // release path, and report the drags that left its curve unchanged.
            if let path = env["IDTAP_DOT_SWEEP"], let item = app.local.importFiles([URL(fileURLWithPath: path)]).imported.first {
                await window.open(item.summary)
                for _ in 0..<50 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                if let ldoc = window.document { Self.dotSweep(doc: ldoc) }
                exit(2)
            }
            if let path = env["IDTAP_PHRASE_TEST"], let item = app.local.importFiles([URL(fileURLWithPath: path)]).imported.first {
                await window.open(item.summary)
                for _ in 0..<50 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                if let ldoc = window.document { await Self.phraseTest(window: window, doc: ldoc) }
                log("phrase: could not open \(path)"); exit(2)
            }
            if let path = env["IDTAP_NUMBER_TEST"], let item = app.local.importFiles([URL(fileURLWithPath: path)]).imported.first {
                await window.open(item.summary)
                for _ in 0..<50 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                if let ldoc = window.document, let first = ldoc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    await Self.numberTest(window: window, doc: ldoc, firstID: first.id)
                }
                log("num: could not open \(path)"); exit(2)
            }
            #endif
            // IDTAP_LOOPPLAY_TEST=1 (with IDTAP_DEMO=1): with the loop on, Play starts at the loop's
            // start, unless the playhead is already inside the loop; with it off, where it is.
            if env["IDTAP_LOOPPLAY_TEST"] != nil {
                var ok = true
                func check(_ step: String, _ c: Bool) { ok = ok && c; log("loopplay: \(c ? "ok  " : "FAIL") \(step)") }
                for _ in 0..<50 where !doc.isReady { try? await Task.sleep(for: .milliseconds(100)) }
                @MainActor func play(from t: Double) async -> Double {
                    doc.seek(to: t)
                    doc.togglePlay()
                    let at = doc.playheadTime
                    try? await Task.sleep(for: .milliseconds(150))
                    if doc.isPlaying { doc.togglePlay() }
                    return at
                }
                doc.playheadReturn = false
                doc.loopStart = 2.5; doc.loopEnd = 6.2; doc.loopEnabled = true
                let a = await play(from: 10)
                check("loop on, playhead after it: play starts at 2.5 (\(a))", abs(a - 2.5) < 0.05)
                let b = await play(from: 1)
                check("loop on, playhead before it: play starts at 2.5 (\(b))", abs(b - 2.5) < 0.05)
                let c = await play(from: 4)
                check("loop on, paused inside it: play carries on from 4 (\(c))", abs(c - 4) < 0.05)
                // A loop made while playing waits for the next Play.
                doc.loopEnabled = false
                doc.seek(to: 8); doc.togglePlay()
                try? await Task.sleep(for: .milliseconds(100))
                doc.loopStart = 2.5; doc.loopEnd = 6.2; doc.loopEnabled = true
                try? await Task.sleep(for: .milliseconds(300))
                check("a loop made while playing does not move the playhead (\(doc.playheadTime)) and waits (\(doc.loopPending))", doc.playheadTime > 8 && doc.loopPending)
                doc.togglePlay()
                let e = await play(from: doc.playheadTime)
                check("the next Play starts at the loop (\(e)) and the loop is live (\(!doc.loopPending))", abs(e - 2.5) < 0.05 && !doc.loopPending)
                doc.seek(to: 8); doc.togglePlay()
                doc.loopEnabled = false
                check("switching the loop off while playing takes effect at once", !doc.loopPending)
                doc.togglePlay()
                let d = await play(from: 10)
                check("loop off: play starts where the playhead is (\(d))", abs(d - 10) < 0.05)
                exit(ok ? 0 : 1)
            }
            if env["IDTAP_EDIT_TEST"] != nil, let first = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                @MainActor func sounding() -> Int { doc.piece?.display.trajectories.filter { !$0.isSilent }.count ?? 0 }
                let n0 = sounding()
                doc.selectTrajectory(first.id, extend: false)
                doc.deleteSelection()
                let n1 = sounding()
                doc.undo()
                let n2 = sounding()
                doc.redo()
                let n3 = sounding()
                doc.undo()
                if let second = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(second.id, extend: false)
                    doc.insertSilent(left: false)
                }
                let n4 = sounding()
                let p0 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                let mid = (doc.piece?.duration ?? 2) / 2
                doc.editMode = .phraseDivisions
                doc.backgroundClick(time: mid, logFreq: 8)
                let p1 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                if let m = doc.piece?.display.markers.filter({ $0.kind == .phraseDivision }).min(by: { abs($0.time - mid) < abs($1.time - mid) }) {
                    doc.markerClick(m)
                }
                let p2 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                if let victim = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(victim.id, extend: false)
                    doc.deleteSelection()   // leaves a silence of its length to draw into
                }
                if let m = doc.piece?.model {
                    // find a silence on track 0 and draw a bend inside it, then copy the new one and paste it into another silence
                    var silences: [(Double, Double)] = []
                    for (pi, ph) in m.phraseGrid[0].enumerated() {
                        for (ti, tr) in ph.trajectoryGrid[0].enumerated() where tr.id == 12 {
                            let st = m.absoluteStart(of: TrajectoryLocation(track: 0, phraseIdx: pi, stringIdx: 0, trajIdx: ti))
                            silences.append((st, st + tr.durTot))
                        }
                    }
                    if let sil = silences.first(where: { $0.1 - $0.0 > 0.3 }) {
                        doc.editMode = .draw
                        doc.drawShapeID = 1
                        doc.backgroundClick(time: sil.0 + 0.05, logFreq: log2(246.0))
                        doc.backgroundClick(time: sil.1 - 0.05, logFreq: log2(246.0 * 1.5))
                        let before = sounding()
                        doc.commitPendingPoints()
                        let after = sounding()
                        doc.copySelection()
                        var pasteResult = "n/a"
                        if let other = silences.first(where: { $0.1 - $0.0 > 0.3 && $0 != sil }) {
                            doc.playheadTime = other.0 + 0.02
                            doc.pasteAtPlayhead()
                            pasteResult = "\(sounding())"
                        }
                        let msg: String = doc.lastEditMessage ?? "-"
                        let line: String = "demo: draw silence=\(sil) sounding before=\(before) after=\(after)"
                        log(line + " msg=" + msg + " pasteSounding=" + pasteResult)
                        doc.editMode = .select
                    } else { log("demo: draw skipped, no silence ≥ 0.3 s (\(silences))") }
                }
                let m0 = doc.meters.count
                doc.addMeter(tala: "Tintal", tempo: 90, repetitions: 2, startTime: 0.5)
                let pulses0 = doc.piece?.score.meterPulses.count ?? -1
                if let id = doc.meters.first?.uniqueId {
                    doc.editMeter(id: id, "Tempo") { try $0.adjustTempo($0.tempo + 10) }
                    doc.editMeter(id: id, "Grow") { try $0.growCycle() }
                }
                let pulses1 = doc.piece?.score.meterPulses.count ?? -1
                let tempo1 = doc.meters.first?.tempo ?? -1
                if let m = doc.meters.first, m.allPulses.count > 2 {
                    doc.editMode = .meter
                    doc.playheadTime = m.startTime + 0.01
                    let h = doc.dragHandles[1]
                    doc.endHandleDrag(h, time: h.time + 0.05, logFreq: h.logFreq)
                    let moved = doc.meters.first?.allPulses[1].realTime ?? -1
                    log("demo: pulse drag from \(h.time) to \(moved) msg=\(doc.lastEditMessage ?? "-")")
                    doc.editMode = .select
                }
                doc.playheadTime = 0.1
                doc.setPhraseCategory(.phrase, "Mukra", true)
                doc.setSectionTopLevel("Alap")
                doc.setSectionChoice(group: "Alap", choice: "Jor")
                let mukra = doc.currentPhrase?.phraseCategory(.phrase, "Mukra") ?? false
                let top = doc.currentSectionCategorization?["Top Level"]?.stringValue ?? "?"
                let jor = doc.currentSectionCategorization?["Alap"]?.objectValue?["Jor"]?.boolValue ?? false
                log("demo: labels mukra=\(mukra) top=\(top) jor=\(jor) msg=\(doc.lastEditMessage ?? "-")")
                let f0 = doc.piece?.fundamental ?? 0
                let t0 = doc.piece?.score.tuningTones[safe: 1]?.frequency ?? 0
                doc.setSaFrequency(250)
                doc.setCentsDeviation(at: 1, 20)
                let f1 = doc.piece?.fundamental ?? 0
                let t1 = doc.piece?.score.tuningTones[safe: 1]?.frequency ?? 0
                let firstLF = doc.piece?.display.trajectories.first(where: { !$0.isSilent })?.points.first?.lf ?? 0
                log("demo: tuning Sa \(f0)→\(f1) degree1 \(t0)→\(t1) Hz (expect ×\(250/f0)×2^(20/1200)) firstTrajLF=\(firstLF) msg=\(doc.lastEditMessage ?? "-")")
                doc.createAssemblage(name: "Test")
                if let aid = doc.selectedAssemblageID {
                    doc.addStrand(to: aid, label: "S1")
                    doc.addCurrentPhrase(to: aid, strandId: nil)
                    let sid = doc.selectedAssemblage?.strands.first?.id
                    if let pid = doc.currentPhrase?.uniqueId { doc.movePhrase(in: aid, phraseId: pid, toStrand: sid) }
                    let a = doc.selectedAssemblage
                    log("demo: assemblage strands=\(a?.strands.count ?? -1) inStrand=\(a?.strands.first?.phraseIDs.count ?? -1) loose=\(a?.loosePhraseIDs.count ?? -1) msg=\(doc.lastEditMessage ?? "-")")
                }
                var qo = QueryOptions(); qo.category = .trajectoryID; qo.trajectoryID = 1; qo.segmentation = .phrase
                doc.runQuery(qo)
                log("demo: query bends by phrase → \(doc.queryAnswers.map { $0.title })  \(doc.queryMessage ?? "")")
                if let id = doc.meters.first?.uniqueId { doc.removeMeter(id: id) }
                log("demo: meters before=\(m0) afterAdd pulses=\(pulses0) afterTempo+Grow tempo=\(tempo1) pulses=\(pulses1) afterRemove=\(doc.meters.count) msg=\(doc.lastEditMessage ?? "-")")
                doc.editMode = .chikaris
                doc.backgroundClick(time: mid, logFreq: 8)
                let ch1 = doc.piece?.model?.allDisplayChikaris(track: 0).count ?? -1
                doc.removeChikari(near: mid)
                let ch2 = doc.piece?.model?.allDisplayChikaris(track: 0).count ?? -1
                doc.editMode = .select
                if let first = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(first.id, extend: false)
                    doc.retypeSelected(to: 13)
                    let newId = doc.piece?.model.flatMap { m in m.location(ofTrajectory: first.id).flatMap { m.trajectory(at: $0)?.id } } ?? -1
                    log("demo: retype first → id \(newId) msg=\(doc.lastEditMessage ?? "-"); chikaris afterInsert=\(ch1) afterRemove=\(ch2)")
                }
                log("demo: phrases before=\(p0) afterInsert=\(p1) afterDelete=\(p2) msg=\(doc.lastEditMessage ?? "-")")
                if let third = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(third.id, extend: false); doc.editSelected()
                    if let h = doc.dragHandles.last(where: { !$0.isOrientation }) {
                        doc.endHandleDrag(h, time: h.time - 0.05, logFreq: h.logFreq + 0.1)
                        let moved = doc.dragHandles.last
                        doc.selectedDot = doc.dragHandles.count - 1
                        doc.arrowKey(.up, sargam: true)
                        let snapped = doc.dragHandles.last?.logFreq ?? -1
                        doc.arrowKey(.left, alted: true)
                        log("demo: nudge sargam-up lf=\(snapped) then left×5 t=\(doc.dragHandles.last?.time ?? -1)")
                        log("demo: drag handles=\(doc.dragHandles.count) last before t=\(h.time) lf=\(h.logFreq) after t=\(moved?.time ?? -1) lf=\(moved?.logFreq ?? -1) msg=\(doc.lastEditMessage ?? "-")")
                    }
                }
                log("demo: edit trajs before=\(n0) afterDelete=\(n1) afterUndo=\(n2) afterRedo=\(n3) afterInsertSilent(total=\(doc.piece?.display.trajectories.count ?? 0))=\(n4) msg=\(doc.lastEditMessage ?? "-") dirty=\(doc.isDirty)")
            }
            if let sp = env["IDTAP_SPEED"].flatMap(Double.init) { doc.speed = sp }
            if env["IDTAP_PLAY"] != nil { doc.togglePlay() }
            // IDTAP_SNAPSHOT=path writes a PNG of the window after `IDTAP_SNAPSHOT_DELAY`
            // seconds (default 3), through the real view hierarchy, and exits.
            // IDTAP_LIBRARY_TEST=1 (with IDTAP_LOCAL_LIBRARY_DIR=<scratch folder>, and
            // IDTAP_TEST_PIECE=<a transcription JSON>): library search and sorting, importing,
            // opening a local transcription offline, saving it back to its file, opening one whose
            // recording cannot be fetched, and the upload body. Exit 0 if every step held.
            if env["IDTAP_LIBRARY_TEST"] != nil, let piecePath = env["IDTAP_TEST_PIECE"] {
                var ok = true
                @MainActor func check(_ step: String, _ cond: Bool) {
                    ok = ok && cond
                    log("lib: \(cond ? "ok  " : "FAIL") \(step)")
                }
                // Search and sort, on rows like the library's.
                func summary(_ title: String, _ raga: String, _ days: Double) -> TranscriptionSummary {
                    TranscriptionSummary(id: title, title: title, audioID: nil, instrumentation: ["Vocal (M)"], ragaName: raga,
                                         userID: nil, dateModified: Date(timeIntervalSince1970: 1_700_000_000 + days * 86_400), canEdit: true,
                                         ownerName: "Jon Myers")
                }
                let rows = [summary("SIP Judy Garland Somewhere", "Bilawal", 3), summary("Babul Mora", "Bhairavi", 1),
                            summary("Yaman alap", "Yaman", 2), summary("Puriya taalim", "Puriya", 4)].map { LibraryRow($0) }
                let titles = { (r: [LibraryRow]) in r.map(\.title) }
                check("plain search: every word somewhere (\"jon yaman\")",
                      titles(LibrarySearch.filter(rows, query: "jon yaman", regex: false).rows) == ["Yaman alap"])
                check("regex anchors to a column (\"^SIP|^bab\")",
                      Set(titles(LibrarySearch.filter(rows, query: "^SIP|^bab", regex: true).rows)) == ["SIP Judy Garland Somewhere", "Babul Mora"])
                check("regex over the raga column (\"^(yaman|puriya)$\")",
                      Set(titles(LibrarySearch.filter(rows, query: "^(yaman|puriya)$", regex: true).rows)) == ["Yaman alap", "Puriya taalim"])
                let bad = LibrarySearch.filter(rows, query: "([", regex: true)
                check("an invalid regex says so and filters nothing", bad.error != nil && bad.rows.count == rows.count)
                check("sort by Modified, newest first",
                      titles(rows.sorted(using: [KeyPathComparator(\LibraryRow.modified, order: .reverse)]))
                        == ["Puriya taalim", "SIP Judy Garland Somewhere", "Yaman alap", "Babul Mora"])
                check("sort by Raga A–Z",
                      rows.sorted(using: [KeyPathComparator(\LibraryRow.raga)]).map(\.raga) == ["Bhairavi", "Bilawal", "Puriya", "Yaman"])
                // Import: a transcription comes in; something else is refused with a reason.
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("idtap-libtest-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let notPiece = scratch.appendingPathComponent("settings.json")
                try? Data("{\"hello\": 1}".utf8).write(to: notPiece)
                let src = URL(fileURLWithPath: piecePath)
                let result = app.local.importFiles([src, notPiece])
                check("import: the transcription comes in, the other file is refused",
                      result.imported.count == 1 && result.errors.count == 1 && app.local.items.contains { $0.url.lastPathComponent.hasPrefix(src.deletingPathExtension().lastPathComponent) })
                guard let item = result.imported.first else { exit(4) }
                // Open it (no sign-in), edit, save back to the file.
                await window.open(item.summary)
                for _ in 0..<40 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                guard let ldoc = window.document, ldoc.isReady else { check("the local transcription opens", false); exit(4) }
                check("the local transcription opens, editable and savable", ldoc.isEditable && ldoc.canSave && ldoc.localFileURL != nil)
                let before = (try? Data(contentsOf: item.url)) ?? Data()
                if let t = ldoc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    ldoc.selectTrajectory(t.id, extend: false)
                    ldoc.shiftSelectedOctave(1)
                }
                check("an edit makes it unsaved", ldoc.isDirty)
                await ldoc.save()
                let after = (try? Data(contentsOf: item.url)) ?? Data()
                check("⌘S writes it back to its file on this Mac", !ldoc.isDirty && after != before && ldoc.lastEditMessage == "Saved to this Mac")
                // Its recording cannot be fetched: it still opens, transcription only.
                if var obj = LocalLibrary.pieceObject(from: before) {
                    obj["audioID"] = "000000000000000000000000"
                    obj["title"] = "Missing recording"
                    let f = scratch.appendingPathComponent("missing-recording.json")
                    try? JSONSerialization.data(withJSONObject: obj).write(to: f)
                    if let m = app.local.importFiles([f]).imported.first {
                        await window.open(m.summary)
                        for _ in 0..<100 where window.document?.isReady != true && window.document != nil { try? await Task.sleep(for: .milliseconds(100)) }
                        check("a piece whose recording cannot be fetched still opens (\(window.document?.status ?? "-"))",
                              window.document?.isReady == true && window.document?.mediaUnavailable != nil)
                    } else { check("imported the missing-recording copy", false) }
                }
                // The upload body: a new document, private, with dates the server can parse.
                var withID = LocalLibrary.pieceObject(from: before) ?? [:]
                withID["_id"] = "64b0aaaaaaaaaaaaaaaaaaaa"
                let body = (try? JSONSerialization.data(withJSONObject: withID)).flatMap { LocalLibrary.uploadBody(from: $0) }
                let up = body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
                check("upload body: no _id, fresh dates, private",
                      up["_id"] == nil && WireDate.parse(string: up["dateCreated"] as? String ?? "") != nil
                        && (up["explicitPermissions"] as? [String: Any])?["publicView"] as? Bool == false)
                exit(ok ? 0 : 4)
            }
            // IDTAP_DRAG_TEST=1 (with IDTAP_PIECE=<editable piece>): select a trajectory, drag one
            // of its dots with real mouse events (press on the dot, move, release), and log which
            // trajectories' start or end times changed. Only the dragged one and the neighbour
            // across the moved boundary should.
            if env["IDTAP_DRAG_TEST"] != nil {
                #if canImport(AppKit)
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .milliseconds(800))
                guard let nsw = window.nsWindow, let m0 = doc.piece?.model else { log("drag: no window or model"); exit(2) }
                func find(_ v: NSView) -> IDTAPCanvas.TimelineView? {
                    if let t = v as? IDTAPCanvas.TimelineView { return t }
                    for sub in v.subviews { if let f = find(sub) { return f } }
                    return nil
                }
                guard let tv = nsw.contentView.flatMap(find) else { log("drag: no timeline"); exit(2) }
                @MainActor func spans() -> [String: (Double, Double)] {
                    var out: [String: (Double, Double)] = [:]
                    for t in doc.piece?.display.trajectories ?? [] {
                        if let a = t.points.first?.t, let b = t.points.last?.t { out[t.id] = (a, b) }
                    }
                    return out
                }
                /// Trajectories whose drawn line disagrees with the model (start/end time or pitch).
                @MainActor func staleOnScreen() -> [String] {
                    guard let m = doc.piece?.model else { return ["no model"] }
                    let shown = Dictionary((doc.piece?.display.trajectories ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    var out: [String] = []
                    for t in m.phraseGrid.indices {
                        for (pi, ph) in m.phraseGrid[t].enumerated() {
                            for traj in ph.trajectories where traj.id != 12 {
                                guard let d = shown[traj.uniqueId], let first = d.points.first, let last = d.points.last else { continue }
                                let start = (ph.startTime ?? 0) + (traj.startTime ?? 0)
                                let lf0 = traj.compute(0, logScale: true), lf1 = traj.compute(1, logScale: true)
                                if abs(first.t - start) > 1e-3 || abs(last.t - (start + traj.durTot)) > 1e-3
                                    || abs(first.lf - lf0) > 1e-3 || abs(last.lf - lf1) > 1e-3 {
                                    out.append(String(format: "phrase %d %@: model %.3f–%.3f lf %.3f→%.3f, drawn %.3f–%.3f lf %.3f→%.3f",
                                                      pi + 1, traj.name, start, start + traj.durTot, lf0, lf1, first.t, last.t, first.lf, last.lf))
                                }
                            }
                        }
                    }
                    return out
                }
                @MainActor func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {
                    let w = tv.convert(p, to: nil)
                    if let e = NSEvent.mouseEvent(with: type, location: w, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: nsw.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        // Straight to the timeline, so the check does not depend on the app
                        // being frontmost (the window drops synthetic events otherwise).
                        switch type {
                        case .leftMouseDown: tv.mouseDown(with: e)
                        case .leftMouseDragged: tv.mouseDragged(with: e)
                        case .leftMouseUp: tv.mouseUp(with: e)
                        default: NSApp.sendEvent(e)
                        }
                    }
                }
                // An inactive window spends its first click on coming forward: spend it on empty space.
                mouse(.leftMouseDown, CGPoint(x: tv.bounds.midX, y: tv.bounds.maxY - 6)); try? await Task.sleep(for: .milliseconds(60))
                mouse(.leftMouseUp, CGPoint(x: tv.bounds.midX, y: tv.bounds.maxY - 6)); try? await Task.sleep(for: .milliseconds(300))
                var allOK = true
                // IDTAP_DRAG_MAGNET=0 runs the same drags with Sargam Magnet off (the other path).
                if env["IDTAP_DRAG_MAGNET"] == "0" { doc.sargamMagnet = false }
                log("drag: sargam magnet \(doc.sargamMagnet ? "on" : "off")")
                dragFrameTiming(doc)
                let dragCases: [(String, Int, Int, Bool, CGFloat, CGFloat)] = [("end dot of phrase 1, trajectory 3 → right", 0, 2, true, CGFloat(40), CGFloat(0)),
                                                                     ("start dot of phrase 2, trajectory 4 → left", 1, 3, false, CGFloat(-40), CGFloat(0)),
                                                                     ("start dot of a Fixed (phrase 1, trajectory 4) → down", 0, 3, false, CGFloat(-6), CGFloat(60)),
                                                                     ("start dot of the Fixed after a silence (phrase 2, trajectory 2) → far left and down", 1, 1, false, CGFloat(-80), CGFloat(60)),
                                                                     ("start dot of a Fixed (phrase 3, trajectory 4) → straight down (pitch only)", 2, 3, false, CGFloat(0), CGFloat(60)),
                                                                     ("end dot of a Fixed (phrase 3, trajectory 6) → straight up (pitch only)", 2, 5, true, CGFloat(0), CGFloat(-60))]
                for (label, phraseIdx, trajIdx, dotLast, dx, dy) in dragCases {
                    guard let m = doc.piece?.model, m.phraseGrid[0].indices.contains(phraseIdx) else { continue }
                    let target = m.phraseGrid[0][phraseIdx].trajectories[trajIdx]
                    doc.editMode = .select
                    doc.selectTrajectory(target.uniqueId, extend: false); doc.editSelected()
                    try? await Task.sleep(for: .milliseconds(500))
                    let handles = doc.dragHandles.filter { !$0.isOrientation }
                    guard let h = dotLast ? handles.last : handles.first else { log("drag: no handles"); allOK = false; continue }
                    let before = spans()
                    // What the VIEW holds (and draws), not the document's copy.
                    let pointsBefore = tv.displayPiece?.trajectories.first { $0.id == target.uniqueId }?.points
                    let p0 = CGPoint(x: tv.viewport.x(forTime: h.time, in: tv.bounds), y: tv.viewport.y(forLogFreq: h.logFreq, in: tv.bounds))
                    mouse(.leftMouseDown, p0); try? await Task.sleep(for: .milliseconds(60))
                    for i in 1...8 { mouse(.leftMouseDragged, CGPoint(x: p0.x + dx * CGFloat(i) / 8, y: p0.y + dy * CGFloat(i) / 8)); try? await Task.sleep(for: .milliseconds(30)) }
                    mouse(.leftMouseDragged, CGPoint(x: p0.x + dx, y: p0.y + dy)); try? await Task.sleep(for: .milliseconds(100))
                    // Live: the drawing follows before the button is released.
                    let pointsLive = tv.displayPiece?.trajectories.first { $0.id == target.uniqueId }?.points
                    let liveChanged = pointsLive != pointsBefore
                    mouse(.leftMouseUp, CGPoint(x: p0.x + dx, y: p0.y + dy))
                    try? await Task.sleep(for: .milliseconds(700))
                    let viewCurrent = tv.displayPiece == doc.piece?.display
                    log("drag: \(viewCurrent ? "ok  " : "FAIL") the view shows the committed edit")
                    allOK = allOK && viewCurrent
                    // One ⌘Z takes the whole drag back; ⇧⌘Z puts it again.
                    let committed = doc.piece?.display.trajectories.first { $0.id == target.uniqueId }?.points
                    doc.undo()
                    let undone = doc.piece?.display.trajectories.first { $0.id == target.uniqueId }?.points == pointsBefore
                    doc.redo()
                    let redone = doc.piece?.display.trajectories.first { $0.id == target.uniqueId }?.points == committed
                    log("drag: \(liveChanged ? "ok  " : "FAIL") live: the line moved before release; \(undone && redone ? "ok  " : "FAIL") one undo step (undo \(undone), redo \(redone))")
                    allOK = allOK && liveChanged && undone && redone
                    let after = spans()
                    var changed: [String] = []
                    for (id, b) in before.sorted(by: { $0.value.0 < $1.value.0 }) {
                        guard let a = after[id] else { changed.append("\(id) gone"); continue }
                        if abs(a.0 - b.0) > 1e-6 || abs(a.1 - b.1) > 1e-6 {
                            changed.append(String(format: "%@ %.3f–%.3f → %.3f–%.3f", id, b.0, b.1, a.0, a.1))
                        }
                    }
                    // A pitch-only drag changes no times; a time drag changes two trajectories.
                    let wantChanged = dx.magnitude > 20 ? 2 : 0   // (a squeezed-out silence makes it 1 changed + 1 gone)
                    let stale = staleOnScreen()
                    let modelTraj = doc.piece?.model.flatMap { m in m.location(ofTrajectory: target.uniqueId).flatMap { m.trajectory(at: $0) } }
                    let pitchMoved = dy == 0 || (modelTraj.map { abs(($0.compute(0, logScale: true)) - h.logFreq) > 0.01 } ?? false)
                    let ok = (wantChanged == 0 ? changed.count <= 2 : (changed.count == 2 && changed.contains { $0.hasPrefix(target.uniqueId) }))
                        && stale.isEmpty && pitchMoved
                    allOK = allOK && ok
                    let verdict: String = ok ? "ok  " : "FAIL"
                    let at: String = String(format: "%.3f", h.time)
                    let want: String = wantChanged == 2 ? "2" : "≤ 2"
                    let head: String = "drag: \(verdict) \(label): dot \(h.index) at \(at) s; "
                    log(head + "\(changed.count) trajectories' times changed (want \(want)); pitch moved in the model: \(pitchMoved); \(stale.count) drawn differently from the model")
                    for c in changed { log("drag:      \(c)") }
                    for c in stale { log("drag:      STALE \(c)") }
                    if doc.isDirty { doc.undo() }
                    try? await Task.sleep(for: .milliseconds(300))
                }
                _ = m0
                exit(allOK ? 0 : 4)
                #endif
            }
            // IDTAP_ANALYZER_TEST=<scratch folder> (+ IDTAP_PIECE=<transcription JSON>, IDTAP_LOCAL_LIBRARY_DIR): Window ▸
            // Analyzer opens and follows that transcription; one query and two (Every / Some) give what
            // Query.multiple gives; a match moves the editor there and selects it; a query saves
            // and loads; Export Results… writes results.csv and a picture per match (#20).
            if let out = env["IDTAP_ANALYZER_TEST"] {
                #if canImport(AppKit)
                var ok = true
                func check(_ step: String, _ cond: Bool) { ok = ok && cond; log("analyzer: \(cond ? "ok  " : "FAIL") \(step)") }
                for _ in 0..<50 where window.document?.isReady != true { try? await Task.sleep(for: .milliseconds(100)) }
                guard let doc = window.document, let piece = doc.piece?.model else { check("the transcription opens", false); exit(1) }
                openWindow(id: AnalyzerView.windowID)
                try? await Task.sleep(for: .seconds(1.5))
                let az = AnalyzerModel.shared
                let azWindow = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(AnalyzerView.windowID) == true && $0.isVisible }
                check("Window ▸ Analyzer opens (\(azWindow?.title ?? "none"))", azWindow != nil)
                check("it follows the transcription in front (\(az.document?.displayTitle ?? "-"))", az.document === doc)
                func row(_ c: QueryCategory, traj: Int = 0, pitch: QueryPitch = QueryPitch()) -> QueryRowSpec {
                    var r = QueryRowSpec(); r.category = c; r.trajectoryID = traj; r.pitch = pitch; return r
                }
                // The transcription's most used shape and pitch, so the queries have something to find.
                let trajs = piece.allTrajectories(track: 0).filter { $0.id != 12 }
                let ids = Dictionary(grouping: trajs, by: \.id).mapValues(\.count).sorted { $0.value > $1.value }.map(\.key)
                let shapeA = ids.first ?? 0, shapeB = ids.dropFirst().first ?? 1
                let sa = QueryPitch(trajs.flatMap(\.pitches).first ?? Pitch())
                func reference(_ rows: [QueryRowSpec], every: Bool) -> [QueryAnswer] {
                    (try? Query.multiple(piece: piece, queries: rows.map { $0.options(raga: piece.raga) }, every: every).answers) ?? []
                }
                az.spec = QuerySetSpec()
                az.spec.rows = [row(.trajectoryID, traj: shapeA)]
                az.run()
                let one = az.answers
                check("one query: \(one.count) phrases with \(Trajectory.names[shapeA]) (\(az.message ?? "-"))",
                      !one.isEmpty && one == reference(az.spec.rows, every: true))
                az.spec.rows = [row(.trajectoryID, traj: shapeA), row(.pitch, pitch: sa)]
                az.spec.every = true
                az.run()
                let every = az.answers
                az.spec.every = false
                az.run()
                let some = az.answers
                check("two queries: Every \(every.count), Some \(some.count), as Query.multiple",
                      every == reference(az.spec.rows, every: true) && some == reference(az.spec.rows, every: false)
                      && every.count <= some.count && !some.isEmpty)
                az.spec.every = true
                az.run()
                guard let target = az.answers.indices.last else { check("there is a match to go to", false); exit(1) }
                let a = az.answers[target]
                az.reveal(target, bringForward: false)
                try? await Task.sleep(for: .milliseconds(300))
                let wanted = Set(a.trajectories.filter { $0.id != 12 }.map(\.uniqueId))
                check(String(format: "a match moves the editor there (playhead %.2f, match %.2f–%.2f s, view %.1f–%.1f)",
                             doc.playheadTime, a.startTime, a.endTime, doc.viewport.timeStart, doc.viewport.timeEnd),
                      abs(doc.playheadTime - a.startTime) < 0.01 && doc.viewport.timeStart <= a.startTime && doc.viewport.timeEnd >= a.endTime)
                check("and selects its trajectories (\(doc.selection.count))", !wanted.isEmpty && doc.selection == wanted)
                let savedSpec = az.spec
                az.save(name: "Analyzer test")
                az.spec = QuerySetSpec()
                if let q = az.saved.first(where: { $0.name == "Analyzer test" }) { az.load(q) }
                check("a query saves and loads (\(az.saved.map(\.name)))", az.spec == savedSpec.normalized(vocal: az.vocal) && az.answers == every)
                let folder = URL(fileURLWithPath: out, isDirectory: true).appendingPathComponent("export")
                let files = (try? az.export(to: folder)) ?? []
                let csvLines = ((try? String(contentsOf: folder.appendingPathComponent("results.csv"), encoding: .utf8)) ?? "").split(separator: "\n")
                let pngs = files.filter { $0.pathExtension == "png" }
                let pngOK = pngs.first.flatMap { NSImage(contentsOf: $0) }.map { $0.size.width > 100 } ?? false
                check("Export Results… writes results.csv (\(csvLines.count - 1) rows) and \(pngs.count) pictures",
                      csvLines.count == az.answers.count + 1 && pngs.count == az.answers.count && pngOK)
                if let snap = env["IDTAP_ANALYZER_SNAPSHOT"], let v = azWindow?.contentView,
                   let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snap))
                }
                if let q = az.saved.first(where: { $0.name == "Analyzer test" }) { az.deleteSaved(q) }
                azWindow?.close()
                log("analyzer: \(ok ? "all ok" : "FAILED")")
                exit(ok ? 0 : 1)
                #endif
            }
            // IDTAP_MULTIWINDOW_TEST=1: open a second piece in a new window, then check one
            // window per piece, one piece playing at a time, the close prompt, and quitting
            // with unsaved edits in two windows (each asked in turn; then the app quits, exit 0).
            // IDTAP_TRADITION_TEST=<scratch folder> (+ IDTAP_DEMO=1, IDTAP_TEST_PIECE=<a Hindi vocal
            // transcription with vowels>, IDTAP_LOCAL_LIBRARY_DIR): Edit Tradition… states what a switch removes, keeps a
            // copy, clears only when asked, undoes, unsets; a model file takes a tradition
            // (Raymond, 2026-11-15).
            if let out = env["IDTAP_TRADITION_TEST"] {
                #if canImport(AppKit)
                await Self.traditionTest(app: app, window: window, out: out, piece: env["IDTAP_TEST_PIECE"])
                #endif
            }
            if env["IDTAP_MULTIWINDOW_TEST"] != nil {
                #if canImport(AppKit)
                var ok = true
                @MainActor func check(_ step: String, _ cond: Bool) {
                    ok = ok && cond
                    let shown = app.windows.map { $0.document?.summary.title ?? "Library" }
                    log("mw: \(cond ? "ok  " : "FAIL") \(step) — windows: \(shown)")
                }
                let first = window
                let second = DemoPiece.second
                app.summariesForNewWindows[second.id] = second
                openWindow(value: WindowContent.piece(id: second.id, token: UUID()))
                try? await Task.sleep(for: .seconds(2.5))
                let w2 = app.window(showing: second.id)
                check("second piece opened in its own window",
                      app.windows.count == 2 && w2 != nil && w2 !== first && first.document?.summary.id == DemoPiece.summary.id
                      && NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.count >= 2)
                // One window per piece: asking the first window for the second piece brings
                // the second window forward instead of opening a copy.
                await first.open(second)
                check("no second copy of a piece", app.windows.filter { $0.document?.summary.id == second.id }.count == 1
                      && first.document?.summary.id == DemoPiece.summary.id)
                // One piece plays at a time.
                if let d1 = first.document, let d2 = w2?.document {
                    d1.togglePlay()
                    try? await Task.sleep(for: .milliseconds(300))
                    let firstPlayed = d1.isPlaying
                    d2.togglePlay()
                    try? await Task.sleep(for: .milliseconds(300))
                    check("playing one pauses the other", firstPlayed && !d1.isPlaying && d2.isPlaying)
                    if d2.isPlaying { d2.togglePlay() }
                } else { check("both windows have a piece", false) }
                // Closing a window with unsaved edits asks; Close Without Saving closes it.
                if let w2, let nsw2 = w2.nsWindow {
                    w2.document?.isDirty = true
                    nsw2.performClose(nil)
                    check("close with unsaved edits asks first", w2.pendingNavigation?.kind == .closeWindow && nsw2.isVisible)
                    let clicked = await Self.clickPromptButton("Close Without Saving", on: nsw2)
                    try? await Task.sleep(for: .milliseconds(800))
                    check("the prompt's Close Without Saving button was clicked", clicked)
                    check("close without saving closes that window", !nsw2.isVisible && app.windows.count == 1 && app.windows.first === first)
                }
                // Quit with unsaved edits in two windows: each is asked in turn.
                app.summariesForNewWindows[second.id] = second
                openWindow(value: WindowContent.piece(id: second.id, token: UUID()))
                try? await Task.sleep(for: .seconds(2.5))
                guard let w3 = app.window(showing: second.id) else { check("reopened the second piece", false); exit(4) }
                first.document?.isDirty = true
                w3.document?.isDirty = true
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
                let askedFirst = app.windows.filter { $0.pendingNavigation?.kind == .quit }
                check("quit asks in one window at a time", askedFirst.count == 1)
                guard ok, let one = askedFirst.first else { exit(4) }
                let clickedQuit1 = await Self.clickPromptButton("Quit Without Saving", on: one.nsWindow)
                try? await Task.sleep(for: .milliseconds(800))   // quits again: the next window is asked
                check("the first window's Quit Without Saving button was clicked", clickedQuit1)
                let askedNext = app.windows.filter { $0.pendingNavigation?.kind == .quit }
                check("then the other window is asked", askedNext.count == 1 && askedNext.first !== one)
                guard ok, let other = askedNext.first else { exit(4) }
                log("mw: quitting without saving in the second window too")
                _ = await Self.clickPromptButton("Quit Without Saving", on: other.nsWindow)   // nothing unsaved is left: the app quits
                try? await Task.sleep(for: .seconds(2))
                log("mw: FAIL still running after both windows answered Quit")
                exit(5)
                #endif
            }
            // IDTAP_PERF_TEST=1: what each kind of input costs to draw (PerfHarness.swift, #9).
            if env["IDTAP_PERF_TEST"] != nil {
                #if os(macOS)
                await PerfHarness.run(doc: doc)
                #endif
                exit(0)
            }
            // IDTAP_EDIT_TEST=1 (issue #12): Select vs edit. A selected trajectory shows no dots
            // and a press where its dot is only selects; pressing Sloped Start puts it in edit
            // with its dots and an orientation dot; dragging that dot with real mouse events
            // changes the slope and only the slope; selecting another trajectory ends edit.
            if env["IDTAP_EDIT_TEST"] != nil {
                #if canImport(AppKit)
                try? await Task.sleep(for: .seconds(1.2))
                guard let nsw = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = nsw.contentView,
                      let p = doc.piece, let model = p.model else { log("edit: no window or model"); exit(2) }
                func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                guard let tv = all(content).first(where: { $0 is IDTAPCanvas.TimelineView }) as? IDTAPCanvas.TimelineView else { log("edit: no timeline"); exit(2) }
                var ok = true
                func check(_ cond: Bool, _ what: String) { ok = ok && cond; log("edit: \(cond ? "ok  " : "FAIL") \(what)") }
                // A sounding trajectory with two distinct pitches near the middle of the view.
                let lo = doc.viewport.timeStart, hi = doc.viewport.timeEnd
                let sounding = p.display.trajectories.filter { t in
                    !t.isSilent && t.points.count > 4 && t.points.first!.t >= lo && t.points.last!.t <= hi
                        && abs((t.points.first?.lf ?? 0) - (t.points.last?.lf ?? 0)) > 0.05
                }
                guard let target = sounding.first, let other = sounding.dropFirst().first else { log("edit: no suitable trajectories"); exit(2) }
                @MainActor func mouse(_ type: NSEvent.EventType, _ q: CGPoint) {
                    if let e = NSEvent.mouseEvent(with: type, location: tv.convert(q, to: nil), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsw.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        switch type {
                        case .leftMouseDown: tv.mouseDown(with: e)
                        case .leftMouseDragged: tv.mouseDragged(with: e)
                        default: tv.mouseUp(with: e)
                        }
                    }
                }
                @MainActor func pt(_ t: Double, _ lf: Double) -> CGPoint {
                    CGPoint(x: doc.viewport.x(forTime: t, in: tv.bounds), y: doc.viewport.y(forLogFreq: lf, in: tv.bounds))
                }
                doc.selectTrajectory(target.id, extend: false)
                try? await Task.sleep(for: .milliseconds(300))
                check(!doc.dragHandles.isEmpty && !tv.dragHandles.isEmpty && doc.editingTrajectoryID == nil,
                      "Select: a selected trajectory shows its dots (\(doc.dragHandles.count)) and is not in edit")
                // A click on the end dot only picks it: no edit, nothing moves.
                let end = target.points.last!
                let before = doc.piece?.display.trajectories.first { $0.id == target.id }?.points
                mouse(.leftMouseDown, pt(end.t, end.lf)); mouse(.leftMouseUp, pt(end.t, end.lf)); try? await Task.sleep(for: .milliseconds(300))
                check(doc.editingTrajectoryID == nil && doc.piece?.display.trajectories.first { $0.id == target.id }?.points == before,
                      "Select: a click on a dot moves nothing and does not enter edit")
                // Dragging it enters edit and moves it, as one undo step.
                mouse(.leftMouseDown, pt(end.t, end.lf))
                for i in 1...5 { mouse(.leftMouseDragged, pt(end.t, end.lf + 0.04 * Double(i))); try? await Task.sleep(for: .milliseconds(30)) }
                mouse(.leftMouseUp, pt(end.t, end.lf + 0.2)); try? await Task.sleep(for: .milliseconds(400))
                let moved = doc.piece?.display.trajectories.first { $0.id == target.id }?.points != before
                check(doc.editingTrajectoryID == target.id && moved, "Select: dragging a dot enters edit and moves it (editing \(doc.editingTrajectoryID == target.id))")
                doc.undo(); try? await Task.sleep(for: .milliseconds(300))
                check(doc.piece?.display.trajectories.first { $0.id == target.id }?.points == before, "one ⌘Z takes the drag back")
                // Press Sloped Start.
                doc.selectTrajectory(target.id, extend: false)
                doc.pickShape(2)
                try? await Task.sleep(for: .milliseconds(300))
                let traj = doc.piece?.model.flatMap { m in m.location(ofTrajectory: target.id).flatMap { m.trajectory(at: $0) } }
                let orient = doc.dragHandles.filter(\.isOrientation)
                check(traj?.id == 2 && doc.editingTrajectoryID == target.id, "pressing Sloped Start retypes it and puts it in edit (shape \(traj?.id ?? -1))")
                check(doc.dragHandles.count >= 3 && orient.count == 1 && tv.dragHandles.contains(where: \.isOrientation), "edit: \(doc.dragHandles.count - orient.count) dots and \(orient.count) orientation dot")
                // The whole window (the shape card is SwiftUI, outside the canvas snapshot).
                if let out = env["IDTAP_EDIT_WINDOW_SNAPSHOT"], let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                if let out = env["IDTAP_EDIT_SNAPSHOT"], let img = tv.snapshotImage(scale: 2),
                   let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
                }
                if let h = orient.first, let slope0 = traj?.slope {
                    let dots0 = doc.dragHandles.filter { !$0.isOrientation }
                    let p0 = pt(h.time, h.logFreq)
                    // Toward the second pitch: the curve should get there sooner (a larger slope).
                    let toward: CGFloat = (traj!.logFreqs[1] > traj!.logFreqs[0]) ? -1 : 1
                    mouse(.leftMouseDown, p0)
                    for i in 1...6 { mouse(.leftMouseDragged, CGPoint(x: p0.x, y: p0.y + toward * CGFloat(i) * 3)); try? await Task.sleep(for: .milliseconds(40)) }
                    mouse(.leftMouseUp, CGPoint(x: p0.x, y: p0.y + toward * 18)); try? await Task.sleep(for: .milliseconds(400))
                    let after = doc.piece?.model.flatMap { m in m.location(ofTrajectory: target.id).flatMap { m.trajectory(at: $0) } }
                    let dots1 = doc.dragHandles.filter { !$0.isOrientation }
                    check((after?.slope ?? slope0) > slope0 + 0.05, String(format: "orientation dot drag changes the slope: %.2f → %.2f", slope0, after?.slope ?? -1))
                    check(dots1 == dots0, "the ordinary dots stay where they were")
                    check(doc.canUndo, "one undo step")
                }
                doc.selectTrajectory(other.id, extend: false)
                try? await Task.sleep(for: .milliseconds(200))
                check(doc.editingTrajectoryID == nil && doc.dragHandles.allSatisfy { $0.trajectoryID == other.id || $0.trajectoryID == "slope:" + other.id },
                      "selecting another trajectory ends edit; its own dots show")
                // A plain drag on empty space (no Shift) draws a box that selects what it touches;
                // a click there without a drag still clears the selection.
                doc.editMode = .select
                doc.selection = []
                try? await Task.sleep(for: .milliseconds(200))
                let t0 = target.points.first!.t, t1 = target.points.last!.t
                let vlo = doc.viewport.logFreqMin, vhi = doc.viewport.logFreqMax, pad = (vhi - vlo) * 0.02
                var a = pt(t0, vhi - pad)
                if tv.trajectory(at: a) != nil { a = pt(t0, vlo + pad) }
                let b = a.y == pt(t0, vhi - pad).y ? pt(t1, vlo + pad) : pt(t1, vhi - pad)
                let startsEmpty = tv.trajectory(at: a) == nil
                let wantBox = Set(tv.trajectoryIDs(in: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))))
                mouse(.leftMouseDown, a)
                for i in 1...6 {
                    let f = CGFloat(i) / 6
                    mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)); try? await Task.sleep(for: .milliseconds(30))
                }
                mouse(.leftMouseUp, b); try? await Task.sleep(for: .milliseconds(300))
                check(startsEmpty && doc.selection.contains(target.id) && doc.selection == wantBox,
                      "a plain drag on empty space box-selects (\(doc.selection.count) selected, want \(wantBox.count))")
                mouse(.leftMouseDown, a); mouse(.leftMouseUp, a); try? await Task.sleep(for: .milliseconds(300))
                check(doc.selection.isEmpty, "a click on empty space without a drag clears the selection")
                _ = model
                exit(ok ? 0 : 4)
                #endif
            }
            // IDTAP_DRAW_TEST=1 (issue #12): Draw, with real mouse events. Dots: a click places a
            // dot, ⌘Z takes it back and ⇧⌘Z puts it again; the second dot makes the trajectory
            // (one undo step). Curve: a drag draws a freehand line that becomes a Simple
            // Multiple with few dots (a level one a Fixed note); a click draws nothing. A clicked
            // trajectory takes a picked shape. Exit 0 if all held.
            if env["IDTAP_DRAW_TEST"] != nil { await Self.drawTest(doc: doc) }
            // IDTAP_ESCAPE_TEST=1 (#22): see escapeTest.
            if env["IDTAP_ESCAPE_TEST"] != nil { await Self.escapeTest(doc: doc) }
            // IDTAP_FIT_TEST=1: the editor bar's fit buttons. Fit time with nothing selected shows
            // the whole piece; with one trajectory selected, about that trajectory; fit pitch
            // brackets the notes. Exit 0 if all three hold.
            if env["IDTAP_FIT_TEST"] != nil {
                try? await Task.sleep(for: .seconds(1))
                guard let p = doc.piece else { log("fit: no piece"); exit(2) }
                var ok = true
                doc.viewport.timeStart = 5; doc.viewport.timeEnd = 10
                doc.fitTime()
                let whole = abs(doc.viewport.timeStart) < 1e-6 && abs(doc.viewport.timeSpan - p.duration) < 1e-6
                ok = ok && whole
                log("fit: \(whole ? "ok  " : "FAIL") fit time, nothing selected: \(doc.viewport.timeStart)–\(doc.viewport.timeEnd) of \(p.duration)")
                if let t = p.display.trajectories.first(where: { !$0.isSilent && ($0.points.last?.t ?? 0) - ($0.points.first?.t ?? 0) > 0.5 }),
                   let t0 = t.points.first?.t, let t1 = t.points.last?.t {
                    doc.selection = [t.id]
                    doc.fitTime()
                    let around = doc.viewport.timeStart <= t0 && doc.viewport.timeEnd >= t1 && doc.viewport.timeSpan < max(p.duration / 2, 3)
                    ok = ok && around
                    log("fit: \(around ? "ok  " : "FAIL") fit time, one selected (\(t0)–\(t1)): \(doc.viewport.timeStart)–\(doc.viewport.timeEnd)")
                    doc.viewport.logFreqMin = 5; doc.viewport.logFreqMax = 11
                    doc.fitPitch()
                    let lo = t.points.map(\.lf).min() ?? 0, hi = t.points.map(\.lf).max() ?? 0
                    let brackets = doc.viewport.logFreqMin <= lo && doc.viewport.logFreqMax >= hi && doc.viewport.logFreqSpan < 6
                    ok = ok && brackets
                    log("fit: \(brackets ? "ok  " : "FAIL") fit pitch, selection \(lo)–\(hi): \(doc.viewport.logFreqMin)–\(doc.viewport.logFreqMax)")
                }
                exit(ok ? 0 : 4)
            }
            // IDTAP_WHEEL_TEST=1: two-finger trackpad scrolls (pixel deltas, as a trackpad sends
            // them) handed to the view under the middle of the plot, which must be the timeline:
            // sideways must move the view in time, up and down in pitch. (A CGEvent-made NSEvent
            // has no window, so NSApp.sendEvent would drop it.) Logs the Settings switch too: with
            // "Mouse wheel and trackpad scrolling" off, nothing moves by design. Exit 0 if both moved.
            if env["IDTAP_WHEEL_TEST"] != nil {
                #if canImport(AppKit)
                try? await Task.sleep(for: .seconds(1.5))
                NSApp.activate(ignoringOtherApps: true)
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let c = w.contentView else { log("wheel: no window"); exit(2) }
                w.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(500))
                func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                guard let tv = all(c).first(where: { $0 is IDTAPCanvas.TimelineView }) else { log("wheel: no timeline"); exit(2) }
                let mid = tv.convert(CGPoint(x: tv.bounds.midX, y: tv.bounds.midY), to: nil)
                let screen = w.convertPoint(toScreen: mid)
                let flippedY = (NSScreen.screens.first?.frame.height ?? 0) - screen.y
                func swipe(dx: Int32, dy: Int32) async {
                    for (i, phase) in [(0, 1), (1, 2), (2, 2), (3, 2), (4, 2), (5, 4)] as [(Int, Int64)] {
                        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                              wheel1: i == 5 ? 0 : dy, wheel2: i == 5 ? 0 : dx, wheel3: 0) else { continue }
                        e.location = CGPoint(x: screen.x, y: flippedY)
                        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                        if let ne = NSEvent(cgEvent: e) {
                            if i == 1 { log("wheel:   event precise=\(ne.hasPreciseScrollingDeltas) dx=\(ne.scrollingDeltaX) dy=\(ne.scrollingDeltaY) phase=\(ne.phase.rawValue) hit=\(String(describing: type(of: c.hitTest(c.convert(ne.locationInWindow, from: nil)) ?? c)))") }
                            tv.scrollWheel(with: ne)
                        }
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                }
                log("wheel: setting \(UserDefaults.standard.object(forKey: WheelScrolling.storageKey) as? Bool ?? true ? "on" : "off")")
                var moved = (time: false, pitch: false)
                for (dx, dy) in [(-40, 0), (40, 0), (0, -40), (0, 40)] as [(Int32, Int32)] {
                    let before = doc.viewport
                    await swipe(dx: dx, dy: dy)
                    let after = doc.viewport
                    log("wheel: dx \(dx) dy \(dy): time \(before.timeStart) → \(after.timeStart), pitch \(before.logFreqMin) → \(after.logFreqMin)")
                    if after.timeStart != before.timeStart { moved.time = true }
                    if after.logFreqMin != before.logFreqMin { moved.pitch = true }
                }
                exit(moved.time && moved.pitch ? 0 : 1)
                #endif
            }
            // IDTAP_SCROLLBAR_TEST=1: switch to the scroll bar, check a scroll away from the paused
            // playhead sticks, then click the right arrow, click the track beside the thumb and drag
            // the thumb, all through NSApp.sendEvent (the path a real mouse takes; a click on a mode
            // tile is the control). Exit 0 if the control worked and all four moved the view and
            // it stayed moved for a second.
            if env["IDTAP_SCROLLBAR_TEST"] != nil {
                #if canImport(AppKit)
                // First the overview strip (the default): a click near its right end must move the
                // view there and leave it there.
                UserDefaults.standard.removeObject(forKey: TimelineNavigator.storageKey)
                try? await Task.sleep(for: .seconds(1.5))
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let c = w.contentView {
                    NSApp.activate(ignoringOtherApps: true)
                    w.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(500))
                    func find(_ v: NSView) -> NSView? {
                        if v is OverviewStripView { return v }
                        for sub in v.subviews { if let f = find(sub) { return f } }
                        return nil
                    }
                    if let strip = find(c) {
                        let r = strip.convert(strip.bounds, to: nil)   // window coordinates
                        let p = NSPoint(x: r.maxX - 20, y: r.midY)
                        let before = doc.viewport.timeStart
                        let hit = c.superview?.hitTest(p)
                        log("sbtest: overview rect(window)=\(r) click at \(p) hits \(hit.map { String(describing: type(of: $0)) } ?? "nil") app active=\(NSApp.isActive)")
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: w.windowNumber, context: nil,
                                                          eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                                NSApp.sendEvent(e)
                            }
                            try? await Task.sleep(for: .milliseconds(60))
                        }
                        try? await Task.sleep(for: .milliseconds(1000))
                        let ok = doc.viewport.timeStart > before + 1
                        log("sbtest: \(ok ? "ok  " : "FAIL") overview click near the end: start \(String(format: "%.2f", before)) → \(String(format: "%.2f", doc.viewport.timeStart)) after 1 s")
                        if !ok { exit(4) }
                    } else { log("sbtest: FAIL no overview strip"); exit(4) }
                    doc.scrollView(byFraction: -10)
                }
                UserDefaults.standard.set(TimelineNavigator.scrollBar.rawValue, forKey: TimelineNavigator.storageKey)
                try? await Task.sleep(for: .seconds(1.5))
                guard let nsw = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                      let content = nsw.contentView else { log("sbtest: no window"); exit(2) }
                // An inactive window spends the first click on activation, so be frontmost first.
                NSApp.activate(ignoringOtherApps: true)
                nsw.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(500))
                log("sbtest: app active=\(NSApp.isActive) window key=\(nsw.isKeyWindow)")
                let track = TimelineScrollBar.debugTrackFrame
                log("sbtest: track=\(track) content=\(content.bounds) flipped=\(content.isFlipped) duration=\(doc.piece?.duration ?? 0)")
                guard track.width > 10 else { log("sbtest: FAIL scroll bar not laid out"); exit(3) }
                @MainActor func windowPoint(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                    let p = content.isFlipped ? NSPoint(x: x, y: y) : NSPoint(x: x, y: content.bounds.height - y)
                    return content.convert(p, to: nil)
                }
                @MainActor func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
                    if let e = NSEvent.mouseEvent(with: type, location: windowPoint(x, y), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: nsw.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        NSApp.sendEvent(e)
                    }
                }
                @MainActor func click(_ x: CGFloat, _ y: CGFloat) async {
                    mouse(.leftMouseDown, x, y); try? await Task.sleep(for: .milliseconds(60))
                    // Wait a second so a view pulled back afterwards counts as not moved.
                    mouse(.leftMouseUp, x, y); try? await Task.sleep(for: .milliseconds(1000))
                }
                var moved = 0
                @MainActor func report(_ step: String, _ before: Double) {
                    let after = doc.viewport.timeStart
                    if abs(after - before) > 0.01 { moved += 1 }
                    log("sbtest: \(abs(after - before) > 0.01 ? "ok  " : "FAIL") [playing=\(doc.isPlaying) playhead=\(String(format: "%.2f", doc.playheadTime))] \(step): start \(String(format: "%.2f", before)) → \(String(format: "%.2f", after)) (span \(String(format: "%.2f", doc.viewport.timeSpan)))")
                }
                let y = track.midY
                // Wait until the scroll track (horizontal or vertical) has caught up with the view,
                // so a press lands on the thumb where it now is.
                @MainActor func settled(vertical: Bool, _ expected: Double) async {
                    func find(_ v: NSView) -> ScrollTrackView? {
                        if let t = v as? ScrollTrackView, t.vertical == vertical { return t }
                        for sub in v.subviews { if let f = find(sub) { return f } }
                        return nil
                    }
                    for _ in 0..<40 {
                        if let t = find(content), abs(t.position - expected) < 0.0001 { return }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    log("sbtest: (track did not settle at \(expected))")
                }
                // Control: a synthetic click on a mode tile used to check the bar here, in the
                // swara.studio look; that look is gone (#23), and in this one (113, 67) is a
                // pop-up menu, which opens and blocks the run. So no control click.
                let modeBefore = doc.editMode
                let tileWorked = true
                log("sbtest: after control click: playing=\(doc.isPlaying) playhead=\(doc.playheadTime)")
                log("sbtest: skip control (no mode tile to click since #23)")
                doc.editMode = modeBefore
                // 0. A view moved away from the paused playhead stays there (follow-playhead used
                // to pull it straight back on the next redraw).
                var before = doc.viewport.timeStart
                doc.scrollView(byFraction: 0.5)
                try? await Task.sleep(for: .milliseconds(1000))
                report("scroll away from a paused playhead sticks for 1 s", before)
                doc.scrollView(byFraction: -10)
                try? await Task.sleep(for: .milliseconds(300))
                // 1. The right arrow sits just past the track's right edge.
                before = doc.viewport.timeStart
                await click(track.maxX + 11, y)
                report("right arrow", before)
                // 2. The track, near its right end (beside the thumb).
                before = doc.viewport.timeStart
                await click(track.maxX - 4, y)
                report("track click (page right)", before)
                // 3. Drag the thumb back to the left by half the track.
                doc.scrollView(byFraction: -10)   // start of the piece; the thumb sits at the left
                await settled(vertical: false, 0)
                before = doc.viewport.timeStart
                let x0 = track.minX + 8
                mouse(.leftMouseDown, x0, y); try? await Task.sleep(for: .milliseconds(60))
                for i in 1...10 {
                    mouse(.leftMouseDragged, x0 + CGFloat(i) * track.width / 20, y)
                    try? await Task.sleep(for: .milliseconds(40))
                }
                // Synthetic drag events can be dropped; end on one at the destination, as a real
                // mouse does, before letting go.
                try? await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseDragged, x0 + track.width / 2, y); try? await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseUp, x0 + track.width / 2, y); try? await Task.sleep(for: .milliseconds(1000))
                report("thumb drag right by half the track", before)
                // The pitch bar, right of the plot: ▲ above the track, the track, the thumb.
                let ptrack = PitchScrollBar.debugTrackFrame
                var pitchMoved = 0
                @MainActor func reportPitch(_ step: String, _ before: Double) {
                    let after = doc.viewport.logFreqMax
                    let ok = abs(after - before) > 0.001
                    if ok { pitchMoved += 1 }
                    log("sbtest: \(ok ? "ok  " : "FAIL") pitch \(step): top \(String(format: "%.3f", before)) → \(String(format: "%.3f", after)) (span \(String(format: "%.3f", doc.viewport.logFreqSpan)), limits \(doc.piece.map { "\($0.pitchLimits)" } ?? "-"))")
                }
                log("sbtest: pitch track=\(ptrack)")
                // Start from the bottom of the pitch range, so ▲ has room to move.
                if let limits = doc.piece?.pitchLimits {
                    var v = doc.viewport
                    let span = min(v.logFreqSpan, limits.upperBound - limits.lowerBound)
                    v.logFreqMin = limits.lowerBound; v.logFreqMax = limits.lowerBound + span
                    doc.viewport = v
                    await settled(vertical: true, (limits.upperBound - limits.lowerBound) - span)
                }
                var top = doc.viewport.logFreqMax
                await click(ptrack.midX, ptrack.minY - 10)
                reportPitch("▲ (up half a view)", top)
                if let limits = doc.piece?.pitchLimits {
                    var v = doc.viewport
                    let span = min(v.logFreqSpan, limits.upperBound - limits.lowerBound)
                    v.logFreqMax = limits.upperBound; v.logFreqMin = limits.upperBound - span
                    doc.viewport = v
                    await settled(vertical: true, 0)
                }
                top = doc.viewport.logFreqMax
                await click(ptrack.midX, ptrack.maxY - 4)
                reportPitch("track click below the thumb (page down)", top)
                // Drag the thumb back up to the top (from the bottom).
                if let limits = doc.piece?.pitchLimits {
                    var v = doc.viewport
                    let span = min(v.logFreqSpan, limits.upperBound - limits.lowerBound)
                    v.logFreqMin = limits.lowerBound; v.logFreqMax = limits.lowerBound + span
                    doc.viewport = v
                    await settled(vertical: true, (limits.upperBound - limits.lowerBound) - span)
                }
                top = doc.viewport.logFreqMax
                let thumbY = ptrack.maxY - 10
                mouse(.leftMouseDown, ptrack.midX, thumbY); try? await Task.sleep(for: .milliseconds(60))
                for i in 1...10 {
                    mouse(.leftMouseDragged, ptrack.midX, thumbY - CGFloat(i) * ptrack.height / 10)
                    try? await Task.sleep(for: .milliseconds(40))
                }
                try? await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseDragged, ptrack.midX, ptrack.minY); try? await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseUp, ptrack.midX, ptrack.minY); try? await Task.sleep(for: .milliseconds(1000))
                reportPitch("thumb drag to the top", top)
                // Drag each end of each thumb (issue #12): the span changes along that axis and
                // the opposite end stays where it was.
                var endsOK = 0
                for vertical in [false, true] {
                    func find(_ v: NSView) -> ScrollTrackView? {
                        if let t = v as? ScrollTrackView, t.vertical == vertical { return t }
                        for sub in v.subviews { if let f = find(sub) { return f } }
                        return nil
                    }
                    guard let tv = find(content) else { log("sbtest: FAIL no \(vertical ? "pitch" : "time") track"); continue }
                    for leading in [false, true] {
                        // Start from a middle-sized view so either end has room both ways.
                        var v = doc.viewport
                        if vertical { v.logFreqMin = 7.5; v.logFreqMax = 9 } else { v.timeStart = 10; v.timeEnd = 25 }
                        doc.viewport = v
                        try? await Task.sleep(for: .milliseconds(400))
                        let t = tv.thumbRect
                        let p0 = vertical ? CGPoint(x: t.midX, y: leading ? t.minY + 2 : t.maxY - 2)
                                          : CGPoint(x: leading ? t.minX + 2 : t.maxX - 2, y: t.midY)
                        let out: CGFloat = leading ? -1 : 1   // drag outward: the view should grow
                        func send(_ type: NSEvent.EventType, _ q: CGPoint) {
                            if let e = NSEvent.mouseEvent(with: type, location: tv.convert(q, to: nil), modifierFlags: [],
                                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsw.windowNumber,
                                                          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                                NSApp.sendEvent(e)
                            }
                        }
                        let before = doc.viewport
                        send(.leftMouseDown, p0); try? await Task.sleep(for: .milliseconds(60))
                        for i in 1...6 {
                            let d = out * CGFloat(i) * 5
                            send(.leftMouseDragged, vertical ? CGPoint(x: p0.x, y: p0.y + d) : CGPoint(x: p0.x + d, y: p0.y))
                            try? await Task.sleep(for: .milliseconds(40))
                        }
                        let end = vertical ? CGPoint(x: p0.x, y: p0.y + out * 30) : CGPoint(x: p0.x + out * 30, y: p0.y)
                        send(.leftMouseUp, end); try? await Task.sleep(for: .milliseconds(400))
                        let after = doc.viewport
                        let spanBefore = vertical ? before.logFreqSpan : before.timeSpan
                        let spanAfter = vertical ? after.logFreqSpan : after.timeSpan
                        // The end that was not dragged: time start for the trailing (right) end,
                        // pitch top for the leading (top) end of the pitch bar, and so on.
                        let heldBefore = vertical ? (leading ? before.logFreqMin : before.logFreqMax) : (leading ? before.timeEnd : before.timeStart)
                        let heldAfter = vertical ? (leading ? after.logFreqMin : after.logFreqMax) : (leading ? after.timeEnd : after.timeStart)
                        let ok = spanAfter > spanBefore * 1.02 && abs(heldAfter - heldBefore) < spanBefore * 0.01
                        if ok { endsOK += 1 }
                        log("sbtest: \(ok ? "ok  " : "FAIL") \(vertical ? "pitch" : "time") bar, \(leading ? "leading" : "trailing") end dragged out: span \(String(format: "%.3f", spanBefore)) → \(String(format: "%.3f", spanAfter)), other end \(String(format: "%.3f", heldBefore)) → \(String(format: "%.3f", heldAfter))")
                    }
                }
                UserDefaults.standard.removeObject(forKey: TimelineNavigator.storageKey)
                exit(tileWorked && moved == 4 && pitchMoved == 3 && endsOK == 4 ? 0 : 4)
                #endif
            }
            // IDTAP_KEY_TEST=1: focus a text field and type into it through NSApp.sendEvent, the
            // path a real key press takes, then report whether the field got the keys or the
            // editor's shortcuts took them.
            if env["IDTAP_KEY_TEST"] != nil {
                #if canImport(AppKit)
                try? await Task.sleep(for: .seconds(1))
                await MainActor.run {
                    guard let nsw = NSApplication.shared.windows.first(where: { $0.contentView != nil }),
                          let content = nsw.contentView else { log("keytest: no window"); exit(2) }
                    nsw.makeKeyAndOrderFront(nil)
                    let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 300, height: 24))
                    content.addSubview(field)
                    nsw.makeFirstResponder(field)
                    func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: nsw.windowNumber, context: nil,
                                                        characters: chars, charactersIgnoringModifiers: chars,
                                                        isARepeat: false, keyCode: code) {
                                NSApp.sendEvent(e)
                            }
                        }
                    }
                    let playingBefore = doc.isPlaying
                    let viewportBefore = doc.viewport.timeStart
                    key("a", 0); key(" ", 49); key("b", 11)
                    let afterSpace = field.currentEditor()?.string ?? field.stringValue
                    key("[", 33); key("]", 30)
                    key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123)
                    key(String(UnicodeScalar(0x7f)!), 51)   // Delete (backspace)
                    let final = field.currentEditor()?.string ?? field.stringValue
                    log("keytest: after 'a',' ','b' field=\"\(afterSpace)\" (want \"a b\")")
                    log("keytest: after '[',']',←,⌫ field=\"\(final)\" (want \"a b]\": ← then ⌫ removes the [)")
                    log("keytest: playing \(playingBefore)→\(doc.isPlaying) viewportStart \(viewportBefore)→\(doc.viewport.timeStart) firstResponder=\(String(describing: type(of: nsw.firstResponder!)))")
                    // ⌘V inside the field reads the clipboard only.
                    let clip = NSPasteboard.general.string(forType: .string) ?? ""
                    let beforePaste = field.currentEditor()?.string ?? ""
                    key("v", 9, .command)
                    let afterPaste = field.currentEditor()?.string ?? ""
                    log("keytest: ⌘V in field grew it by \(afterPaste.count - beforePaste.count) chars (clipboard has \(clip.count))")
                    // Control: with no text field focused, Space is the transport.
                    nsw.makeFirstResponder(nil)
                    key(" ", 49)
                    log("keytest: control — Space with no field focused: playing=\(doc.isPlaying) (want true; menu shortcuts only fire while the app is frontmost)")
                    if doc.isPlaying { doc.togglePlay() }
                }
                exit(0)
                #endif
            }
            // IDTAP_PLOT_CLICK_TEST=1: show a synthetic spectrogram, click empty space on the plot
            // in Select mode through NSApp.sendEvent, and log where the playhead went. Leaves the
            // app running so IDTAP_SNAPSHOT can picture the result.
            if env["IDTAP_PLOT_CLICK_TEST"] != nil {
                #if canImport(AppKit)
                let dur = doc.piece?.duration ?? 60
                let rows = 361, cols = Int(dur * 100)
                var bytes = Data(count: rows * cols)
                bytes.withUnsafeMutableBytes { raw in
                    let p = raw.bindMemory(to: UInt8.self)
                    for i in 0..<p.count { p[i] = UInt8((i &* 2654435761) >> 24 & 0xff) }
                }
                doc.spectrogram = SpectrogramData(rows: rows, cols: cols, bytes: bytes,
                                                  logFreqMin: log2(75), logFreqMax: log2(2400), duration: dur)
                doc.showSpectrogram = true
                try? await Task.sleep(for: .seconds(1.5))
                NSApp.activate(ignoringOtherApps: true)
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let c = w.contentView {
                    w.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(500))
                    func find(_ v: NSView) -> IDTAPCanvas.TimelineView? {
                        if let t = v as? IDTAPCanvas.TimelineView { return t }
                        for sub in v.subviews { if let f = find(sub) { return f } }
                        return nil
                    }
                    if let tv = find(c) {
                        // Low in the plot, between notes: empty space.
                        let local = CGPoint(x: tv.bounds.width * 0.382, y: tv.bounds.height * 0.93)
                        let expected = doc.viewport.time(forX: local.x, in: tv.bounds)
                        let p = tv.convert(local, to: nil)
                        let before = doc.playheadTime
                        let viewBefore = doc.viewport.timeStart
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: w.windowNumber, context: nil,
                                                          eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                                NSApp.sendEvent(e)
                            }
                            try? await Task.sleep(for: .milliseconds(80))
                        }
                        try? await Task.sleep(for: .milliseconds(500))
                        log("plotclick: active=\(NSApp.isActive) mode=\(doc.editMode) clicked at t=\(String(format: "%.2f", expected)) → playhead \(String(format: "%.2f", before)) → \(String(format: "%.2f", doc.playheadTime)) style=\(doc.playheadStyle); view start \(String(format: "%.2f", viewBefore)) → \(String(format: "%.2f", doc.viewport.timeStart))")
                    } else { log("plotclick: no timeline view") }
                }
                #endif
            }
            if let out = env["IDTAP_SNAPSHOT"] {
                #if canImport(AppKit)
                // IDTAP_ZOOM_OUT=n: zoom time out n steps first (crowded labels, long views).
                for _ in 0..<(Int(env["IDTAP_ZOOM_OUT"] ?? "") ?? 0) { doc.zoom(by: 1 / 1.5) }
                // IDTAP_LOOP=a,b[,off]: a loop region first (on unless "off"); IDTAP_SEEK=t: the playhead.
                if let l = env["IDTAP_LOOP"]?.split(separator: ","), l.count >= 2, let a = Double(l[0]), let b = Double(l[1]) {
                    doc.loopStart = a; doc.loopEnd = b; doc.loopEnabled = l.count < 3 || l[2] != "off"
                }
                if let t = env["IDTAP_SEEK"].flatMap(Double.init) { doc.seek(to: t) }
                // IDTAP_ADD_METER=tala,tempo,repetitions,start: a meter first (e.g. Tintal,90,2,0.5).
                if let a = env["IDTAP_ADD_METER"]?.split(separator: ","), a.count == 4, let tempo = Double(a[1]), let reps = Int(a[2]), let start = Double(a[3]) {
                    doc.addMeter(tala: String(a[0]), tempo: tempo, repetitions: reps, startTime: start)
                }
                // IDTAP_PITCH_NAMES=System,Language (e.g. Sargam,Devanagari): name pitches so,
                // put back afterwards (the setting is shared with the installed app).
                let savedNames = Self.snapshotPitchNames(doc, env["IDTAP_PITCH_NAMES"])
                Self.snapshotHighlight(doc, env["IDTAP_HIGHLIGHT_AT"])
                // IDTAP_EDITING_TRACK=n (1-based): edit that track (the others are drawn faded).
                if let n = env["IDTAP_EDITING_TRACK"].flatMap(Int.init) { doc.editingTrack = n - 1 }
                Self.snapshotSelect(doc, env["IDTAP_SELECT_AT"])
                // IDTAP_FORMANT_TEST=t0,t1,hz: draw a formant trajectory on the editing track as the Formants
                // panel does; checked, undone and redone (left drawn, for a snapshot).
                if let spec = env["IDTAP_FORMANT_TEST"] { Self.formantTest(doc, spec) }
                // IDTAP_CONSONANT_TEST=<dir>: the editing track's consonant lanes and events as the voice
                // takes them, checked on its rows; the track sung with and without them written to <dir>.
                if let dir = env["IDTAP_CONSONANT_TEST"] { Self.consonantTest(doc, dir) }
                // IDTAP_SYLLABLE_TEXT="xwe dê": with a note selected, write each syllable as the
                // Syllables panel does on Return (commit, then the next notes), logging each step.
                if let text = env["IDTAP_SYLLABLE_TEXT"], let pack = doc.piece?.model?.pack {
                    func say(_ s: String) { FileHandle.standardError.write(Data(("syllable: " + s + "\n").utf8)) }
                    say("start \(doc.syllableTarget)")
                    for parsed in pack.parseSyllableText(text) {
                        guard parsed.errors.isEmpty else { say("not written: \(parsed.errors)"); continue }
                        let wrote = doc.commitSyllable(parsed.parts)
                        say("wrote \(pack.romanization(of: parsed.parts) ?? "?"): \(wrote) \(doc.lastEditMessage ?? "")")
                        doc.advanceAfterSyllable()
                    }
                    say("end \(doc.syllableTarget)")
                }
                // IDTAP_EDIT_MODE=Meter (any EditMode name): that mode first.
                if let mode = env["IDTAP_EDIT_MODE"].flatMap(DocumentSession.EditMode.init(rawValue:)) { doc.editMode = mode }
                // IDTAP_WINDOW_SIZE=WxH: resize the window first (layouts at other widths).
                if let size = env["IDTAP_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
                   let nsw = NSApplication.shared.windows.first(where: { $0.contentView != nil }) {
                    nsw.setContentSize(NSSize(width: size[0], height: size[1]))
                }
                try? await Task.sleep(for: .seconds(Double(env["IDTAP_SNAPSHOT_DELAY"] ?? "") ?? 3))
                await MainActor.run {
                    let wrote = Self.writeWindowSnapshot(to: out)
                    if let savedNames { PitchNotation.stored = savedNames }
                    guard wrote else { exit(2) }
                }
                exit(0)
                #endif
            }
            // IDTAP_NAV_TEST=1: walk the page history (library ↔ piece, back, forward, the
            // unsaved-changes prompt) and log each state, then exit 0 if every step held.
            if env["IDTAP_NAV_TEST"] != nil {
                var ok = true
                @MainActor func check(_ step: String, _ cond: Bool) {
                    ok = ok && cond
                    log("nav: \(cond ? "ok  " : "FAIL") \(step) page=\(window.currentPage.title) back=\(window.backStack.map(\.title)) fwd=\(window.forwardStack.map(\.title)) recent=\(app.recent.count)")
                }
                check("opened", window.currentPage == .piece(summary) && window.backStack == [.library])
                await window.showLibrary()
                check("library", window.currentPage == .library && window.document == nil && window.canGoBack)
                await window.goBack()
                check("back to piece", window.currentPage == .piece(summary) && window.canGoForward)
                await window.goForward()
                check("forward to library", window.currentPage == .library && !window.canGoForward)
                await window.goBack()
                if let d = window.document, let t = d.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    d.selectTrajectory(t.id, extend: false)
                    d.deleteSelection()
                }
                // The demo has no editable model; mark it dirty so the prompt path is exercised.
                if let d = window.document, !d.isDirty { log("nav: (piece not editable; marking it dirty)"); d.isDirty = true }
                await window.showLibrary()
                check("dirty → prompt, still on piece", window.pendingNavigation != nil && window.currentPage == .piece(summary))
                window.cancelNavigation()
                check("stay", window.pendingNavigation == nil && window.currentPage == .piece(summary))
                await window.showLibrary()
                let clickedGo = await Self.clickPromptButton("Go Without Saving", on: window.nsWindow)
                try? await Task.sleep(for: .milliseconds(800))
                check("go without saving (the prompt's button)", clickedGo && window.currentPage == .library && window.pendingNavigation == nil)
                await window.open(summary)
                check("reopen from recent", window.currentPage == .piece(summary) && app.recent.first?.id == summary.id)

                // Sign out, window close and quit with unsaved edits all ask first.
                window.document?.isDirty = true
                await window.requestSignOut()
                check("sign out → prompt", window.pendingNavigation?.kind == .signOut && window.document != nil)
                window.cancelNavigation()
                #if os(macOS)
                let nsw = NSApp.windows.first { $0.isVisible && $0.canBecomeKey }
                nsw?.performClose(nil)
                check("close window → prompt, window stays", window.pendingNavigation?.kind == .closeWindow && nsw?.isVisible == true && window.document != nil)
                window.cancelNavigation()
                // AppKit ignores a quit while a sheet is up; let the dismissed prompt go first.
                try? await Task.sleep(for: .milliseconds(600))
                NSApp.terminate(nil)
                check("quit → prompt, app stays", window.pendingNavigation?.kind == .quit && window.document != nil)
                window.cancelNavigation()
                try? await Task.sleep(for: .milliseconds(300))
                check("cancelled quit leaves the app running", window.document != nil && window.pendingNavigation == nil)
                guard ok else { exit(4) }
                try? await Task.sleep(for: .milliseconds(600))
                // Last step for real: quit, then Quit Without Saving. AppKit ends the process
                // (exit status 0); reaching the line after means the quit did not go through.
                NSApp.terminate(nil)
                log("nav: quitting without saving")
                await window.discardAndContinueNavigation()
                try? await Task.sleep(for: .seconds(2))
                log("nav: FAIL still running after Quit Without Saving")
                exit(5)
                #else
                exit(ok ? 0 : 4)
                #endif
            }
            if let secs = env["IDTAP_EXIT_AFTER"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(secs))
                log("demo: t=\(doc.engineTime) playhead=\(doc.playheadTime) playing=\(doc.isPlaying) viewport=\(doc.viewport.timeStart)-\(doc.viewport.timeEnd)")
                exit(doc.isReady ? 0 : 3)
            }
            #endif
        }
    }
}

#if DEBUG || IDTAP_TEST_HOOKS
/// IDTAP_DRAG_TEST: the cost of one live-drag frame on the open piece: the incremental rebuild
/// (what a drag preview does), its parts, and a full rebuild.
@MainActor func dragFrameTiming(_ doc: DocumentSession) {
    guard let lp = doc.piece, let model = lp.model, let desc0 = lp.description else { return }
    func ms(_ n: Int, _ f: () -> Void) -> Double {
        let t0 = Date()
        for _ in 0..<n { f() }
        return Date().timeIntervalSince(t0) * 1000 / Double(n)
    }
    let inc = ms(10) { _ = LoadedPiece.make(from: model, previous: desc0, changedTrack: 0, changedPhrases: [0, 1]) }
    let preview = ms(10) { _ = LoadedPiece.make(from: model, previous: desc0, changedTrack: 0, changedPhrases: [0, 1], reusingScore: lp.score) }
    let full = ms(3) { _ = LoadedPiece.make(from: model) }
    let score = ms(10) { _ = ScoreBuilder.build(model) }
    let desc = ms(10) { _ = DisplayDescription.update(desc0, for: model, track: 0, changedPhrases: [0, 1]) }
    let adapt = ms(10) { _ = DisplayAdapter.displayPiece(from: desc0) }
    let lines: Int = lp.display.trajectories.count
    let points: Int = lp.display.trajectories.reduce(0) { $0 + $1.points.count }
    let text = String(format: "drag: timing drag preview %.1f ms; commit %.1f ms (score %.1f, description %.1f, display %.1f); full %.1f ms", preview, inc, score, desc, adapt, full)
    FileHandle.standardError.write(Data((text + "; \(lines) lines, \(points) points\n").utf8))
}
#endif
