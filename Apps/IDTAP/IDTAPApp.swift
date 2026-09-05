import IDTAPAPI
import SwiftUI

// IDTAP — native shell. Motion policy: nothing translates smoothly. The root disables SwiftUI's
// implicit animations for the whole tree; views that need a fade opt in explicitly with an
// opacity-only transaction.

@main
struct IDTAPApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("IDTAP") {
            RootView()
                .environment(model)
                .transaction { $0.animation = nil }
                .frame(minWidth: 900, minHeight: 560)
        }
        #if os(macOS)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {
                Button("Save") { Task { await model.document?.save() } }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(!(model.document?.canSave ?? false))
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.document?.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!(model.document?.canUndo ?? false))
                Button("Redo") { model.document?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!(model.document?.canRedo ?? false))
            }
            CommandMenu("Edit Transcription") {
                Button("Delete Selected") { model.document?.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(model.document?.selection.isEmpty ?? true)
                Divider()
                Button("Insert Silence Left") { model.document?.insertSilent(left: true) }
                Button("Insert Silence Right") { model.document?.insertSilent(left: false) }
                Button("Insert Fixed Left") { model.document?.insertFixed(left: true) }
                Button("Insert Fixed Right") { model.document?.insertFixed(left: false) }
                Divider()
                Button("Slope Up") { model.document?.nudgeSelectedSlope(up: true) }
                    .keyboardShortcut("]", modifiers: [])
                Button("Slope Down") { model.document?.nudgeSelectedSlope(up: false) }
                    .keyboardShortcut("[", modifiers: [])
                Divider()
                Button("Clear Selection") { model.document?.selection = [] }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            CommandMenu("Transport") {
                Button(model.document?.isPlaying == true ? "Pause" : "Play") { model.document?.togglePlay() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(model.document == nil)
                Button("Back 15 s") { model.document?.nudge(by: -15) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Forward 15 s") { model.document?.nudge(by: 15) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Previous Phrase") { model.document?.goToPreviousPhrase() }
                    .keyboardShortcut(.upArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Next Phrase") { model.document?.goToNextPhrase() }
                    .keyboardShortcut(.downArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Divider()
                Button("Scroll Left") { model.document?.stepScroll(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Scroll Right") { model.document?.stepScroll(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Zoom In") { model.document?.zoom(by: 1.5) }
                    .keyboardShortcut("=", modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Zoom Out") { model.document?.zoom(by: 1 / 1.5) }
                    .keyboardShortcut("-", modifiers: [.command])
                    .disabled(model.document == nil)
            }
        }
        #endif
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let doc = model.document {
                PlayerView(document: doc)
            } else {
                LibraryView()
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.lastError != nil },
            set: { if !$0 { model.lastError = nil } }
        )) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        .task {
            // Shell verification controls, via environment (AppKit parses argv itself and swallows
            // some flag combinations): IDTAP_DEMO=1 | IDTAP_PIECE=path, IDTAP_PLAY=1,
            // IDTAP_SPEED=0.5, IDTAP_RECORDING=path, IDTAP_EXIT_AFTER=seconds, IDTAP_RENDER=out.wav.
            let env = ProcessInfo.processInfo.environment
            func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
            if let out = env["IDTAP_RENDER"] {
                DemoRender.write(to: URL(fileURLWithPath: out), seconds: 24)
                exit(0)
            }
            var summary = DemoPiece.summary
            if let path = env["IDTAP_PIECE"] {
                // A raw transcription document, or a contract fixture wrapping one in `pieceJson`.
                let url = URL(fileURLWithPath: path)
                guard var data = try? Data(contentsOf: url) else { log("demo: cannot read \(url.path)"); exit(2) }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let inner = obj["pieceJson"], let unwrapped = try? JSONSerialization.data(withJSONObject: inner) {
                    data = unwrapped
                }
                let id = "local:" + url.lastPathComponent
                (model.client as? DemoAwareClient)?.localDocuments[id] = data
                summary = TranscriptionSummary(id: id, title: url.lastPathComponent, audioID: nil, instrumentation: [],
                                               ragaName: nil, userID: nil, dateModified: nil, canEdit: false)
            } else if env["IDTAP_DEMO"] == nil { return }
            log("demo: opening \(summary.title)")
            await model.open(summary)
            guard let doc = model.document else { log("demo: open failed: \(model.lastError ?? "?")"); exit(2) }
            log("demo: status=\(doc.status) ready=\(doc.isReady)")
            if let p = doc.piece {
                log("demo: piece '\(p.title)' dur=\(p.duration) fund=\(p.fundamental) tracks=\(p.tracks.map { $0.name }) trajs=\(p.display.trajectories.count) markers=\(p.display.markers.count) segments=\(p.score.tracks.map { $0.strings.map { $0.segments.count } }) pulses=\(p.score.meterPulses.count) tuning=\(p.score.tuningTones.map { $0.label })")
            }
            if let rec = env["IDTAP_RECORDING"] {
                do {
                    try await doc.attachRecording(url: URL(fileURLWithPath: rec))
                    log("demo: recording attached, \(doc.recordingDuration ?? -1) s")
                } catch { log("demo: recording failed: \(error)") }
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
                if let third = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(third.id, extend: false)
                    if let h = doc.dragHandles.last {
                        doc.endHandleDrag(h, time: h.time - 0.05, logFreq: h.logFreq + 0.1)
                        let moved = doc.dragHandles.last
                        log("demo: drag handles=\(doc.dragHandles.count) last before t=\(h.time) lf=\(h.logFreq) after t=\(moved?.time ?? -1) lf=\(moved?.logFreq ?? -1) msg=\(doc.lastEditMessage ?? "-")")
                    }
                }
                log("demo: edit trajs before=\(n0) afterDelete=\(n1) afterUndo=\(n2) afterRedo=\(n3) afterInsertSilent(total=\(doc.piece?.display.trajectories.count ?? 0))=\(n4) msg=\(doc.lastEditMessage ?? "-") dirty=\(doc.isDirty)")
            }
            if let sp = env["IDTAP_SPEED"].flatMap(Double.init) { doc.speed = sp }
            if env["IDTAP_PLAY"] != nil { doc.togglePlay() }
            if let secs = env["IDTAP_EXIT_AFTER"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(secs))
                log("demo: t=\(doc.engineTime) playhead=\(doc.playheadTime) playing=\(doc.isPlaying) viewport=\(doc.viewport.timeStart)-\(doc.viewport.timeEnd)")
                exit(doc.isReady ? 0 : 3)
            }
        }
    }
}
