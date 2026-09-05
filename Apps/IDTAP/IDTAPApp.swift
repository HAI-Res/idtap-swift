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
            // `--demo` (and optional `--play`, `--exit-after N`): open the synthetic piece without
            // sign-in and report progress on stderr, so the whole path — engine, output device,
            // timeline view — can be verified from a shell.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
                // Offline render of the demo score to a WAV, no device involved.
                DemoRender.write(to: URL(fileURLWithPath: args[i + 1]), seconds: 24)
                exit(0)
            }
            var summary = DemoPiece.summary
            if let i = args.firstIndex(of: "--piece"), i + 1 < args.count {
                // A raw transcription document, or a contract fixture wrapping one in `pieceJson`.
                let url = URL(fileURLWithPath: args[i + 1])
                guard var data = try? Data(contentsOf: url) else {
                    FileHandle.standardError.write(Data("demo: cannot read \(url.path)\n".utf8)); exit(2)
                }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let inner = obj["pieceJson"], let unwrapped = try? JSONSerialization.data(withJSONObject: inner) {
                    data = unwrapped
                }
                let id = "local:" + url.lastPathComponent
                (model.client as? DemoAwareClient)?.localDocuments[id] = data
                summary = TranscriptionSummary(id: id, title: url.lastPathComponent, audioID: nil, instrumentation: [],
                                               ragaName: nil, userID: nil, dateModified: nil, canEdit: false)
            } else if !args.contains("--demo") { return }
            FileHandle.standardError.write(Data("demo: opening \(summary.title)\n".utf8))
            await model.open(summary)
            guard let doc = model.document else {
                FileHandle.standardError.write(Data("demo: open failed: \(model.lastError ?? "?")\n".utf8))
                exit(2)
            }
            FileHandle.standardError.write(Data("demo: status=\(doc.status) ready=\(doc.isReady)\n".utf8))
            if let p = doc.piece {
                FileHandle.standardError.write(Data("demo: piece '\(p.title)' dur=\(p.duration) fund=\(p.fundamental) tracks=\(p.tracks.map { $0.name }) trajs=\(p.display.trajectories.count) markers=\(p.display.markers.count) segments=\(p.score.tracks.map { $0.strings.map { $0.segments.count } }) pulses=\(p.score.meterPulses.count) tuning=\(p.score.tuningTones.map { $0.label })\n".utf8))
            }
            if let i = args.firstIndex(of: "--recording"), i + 1 < args.count {
                do {
                    try await doc.attachRecording(url: URL(fileURLWithPath: args[i + 1]))
                    FileHandle.standardError.write(Data("demo: recording attached, \(doc.recordingDuration ?? -1) s\n".utf8))
                } catch {
                    FileHandle.standardError.write(Data("demo: recording failed: \(error)\n".utf8))
                }
            }
            if let i = args.firstIndex(of: "--speed"), i + 1 < args.count, let sp = Double(args[i + 1]) { doc.speed = sp }
            if args.contains("--play") { doc.togglePlay() }
            if let i = args.firstIndex(of: "--exit-after"), i + 1 < args.count, let secs = Double(args[i + 1]) {
                try? await Task.sleep(for: .seconds(secs))
                FileHandle.standardError.write(Data("demo: t=\(doc.engineTime) playhead=\(doc.playheadTime) playing=\(doc.isPlaying) viewport=\(doc.viewport.timeStart)-\(doc.viewport.timeEnd)\n".utf8))
                exit(doc.isReady ? 0 : 3)
            }
        }
    }
}
