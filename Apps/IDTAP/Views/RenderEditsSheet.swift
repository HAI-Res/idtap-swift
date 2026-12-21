#if os(macOS)
import SwiftUI
import IDTAPCore

/// Edit Transcription ▸ Render Edits… (EditRenderer): saves the transcription, renders its recording
/// so it follows the edited track, and makes "<title> (edited audio)" to compare with the original.
struct RenderEditsSheet: View {
    let document: DocumentSession
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var renderer = EditRenderer()
    @State private var error: String?
    @State private var made: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Render Edits").font(.title3.weight(.semibold))
            Text("The recording is rebuilt so it follows this track as you edited it. What you didn't edit comes out as sung; edited notes follow the drawn line, keeping the singer's vibrato. The result is a new transcription, “\(title) (edited audio)”, to compare with this one.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if renderer.isRunning {
                ProgressView().progressViewStyle(.linear)
                Text(renderer.phase).font(.caption).foregroundStyle(.secondary)
            }
            if made != nil {
                Text(summary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if let made {
                    Button("Open Side by Side") { open(made) }.keyboardShortcut(.defaultAction)
                }
                Button(renderer.isRunning ? "Cancel" : "Close", role: .cancel) {
                    if renderer.isRunning { renderer.cancel() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task { await start() }
        .onChange(of: renderer.state) { _, state in
            switch state {
            case .finished(let url): made = url; model.local.reload()
            case .failed(let message): error = message
            case .cancelled: dismiss()
            case .idle, .running: break
            }
        }
    }

    private var title: String { document.piece?.model?.title ?? document.summary.title }

    /// What the renderer changed, from its report.
    private var summary: String {
        let r = renderer.report
        var parts: [String] = []
        if let reshaped = r["reshaped_trajectories"] as? [Int] { parts.append(reshaped.isEmpty ? "No trajectory's pitch changed." : "\(reshaped.count) trajectories re-pitched.") }
        if let timing = r["timing"] as? String { parts.append("Timing: \(timing).") }
        if let muted = r["frames_muted"] as? Int, muted > 0 { parts.append(String(format: "%.2f s muted.", Double(muted) * 0.005)) }
        if let unrenderable = r["frames_silence_to_note_unrenderable"] as? Int, unrenderable > 20 {
            parts.append(String(format: "%.2f s of notes where nothing was sung stay silent.", Double(unrenderable) * 0.005))
        }
        if let err = r["output_pitch_error_c"] as? [String: Any], let med = err["edited_median"] as? Double {
            parts.append(String(format: "Edited notes land within %.1f cents (median).", med))
        }
        return "Done. " + parts.joined(separator: " ")
    }

    private func start() async {
        guard let edited0 = document.piece?.model else { error = "This transcription isn't open for editing."; return }
        if let p = EditRenderer.problem() { error = p; return }
        if document.isDirty {
            await document.save()
            if document.isDirty { error = "Save the transcription first (\(document.lastEditMessage ?? "it could not be saved"))."; return }
        }
        switch EditRenderer.source(transcription: document.localFileURL, track: document.editingTrack,
                                   recording: document.transcribableRecording) {
        case .failure(let e): error = e.text
        case .success(let source): renderer.start(source, title: title, edited: document.piece?.model ?? edited0)
        }
    }

    private func open(_ file: URL) {
        guard let data = try? Data(contentsOf: file), let s = LocalLibrary.summary(from: data, url: file) else { return }
        dismiss()
        if let other = model.window(showing: s.id) { other.bringToFront(); return }
        model.summariesForNewWindows[s.id] = s
        openWindow(value: WindowContent.piece(id: s.id, token: UUID()))
    }
}
#endif
