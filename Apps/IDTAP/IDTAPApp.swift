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
