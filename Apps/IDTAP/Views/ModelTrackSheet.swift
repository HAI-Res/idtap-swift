#if os(macOS)
import SwiftUI
import IDTAPCore

/// Edit Transcription ▸ Transcribe into New Track… (#17): the pinned model transcribes the
/// open transcription's recording, with its Sa and raga, and the result becomes a new track
/// titled "Model" beside the existing ones. The model's original output is kept for training
/// pairs (ModelOutputStore), as for Transcribe Recording….
struct ModelTrackSheet: View {
    let document: DocumentSession
    @Environment(\.dismiss) private var dismiss
    @State private var transcriber = ModelTranscriber()
    @State private var finishing: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Transcribe into a New Track").font(.title3.weight(.semibold))
            Text("The model transcribes this transcription's recording, using its Sa (\(saText)), and adds the result as a new track called “Model”. Your tracks are not changed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if transcriber.isRunning {
                if transcriber.total > 0 {
                    ProgressView(value: Double(transcriber.done), total: Double(transcriber.total))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(transcriber.phase).font(.caption).foregroundStyle(.secondary)
            }
            if let finishing {
                ProgressView().progressViewStyle(.linear)
                Text(finishing).font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(transcriber.isRunning ? "Cancel" : "Close", role: .cancel) {
                    if transcriber.isRunning { transcriber.cancel() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(finishing != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear(perform: start)
        .onChange(of: transcriber.state) { _, state in
            switch state {
            case .finished(let out): Task { await finish(out) }
            case .failed(let message): error = message
            case .cancelled: dismiss()
            case .idle, .running: break
            }
        }
    }

    private var saText: String {
        document.piece?.model.map { String(format: "%.1f Hz", $0.raga.fundamental) } ?? "–"
    }

    private func start() {
        guard let audio = document.transcribableRecording, let m = document.piece?.model else {
            error = "This transcription has no whole recording to transcribe."
            return
        }
        transcriber.start(audio: audio, title: "Model", raga: m.raga.name,
                          female: document.modelTrackInstrument == .vocalF, tonic: m.raga.fundamental)
    }

    private func finish(_ out: URL) async {
        finishing = "Dividing into phrases…"
        defer { finishing = nil }
        let divisions = transcriber.phraseDivisions
        let divideError = await Task.detached(priority: .userInitiated) { () -> String? in
            do { _ = try ModelTranscriber.dividePhrases(file: out, at: divisions); return nil }
            catch { return "Transcribed, but it could not be divided into phrases: \(error.localizedDescription)" }
        }.value
        let added: (index: Int, phrases: Data)
        do {
            added = try document.addModelTrack(from: out)
        } catch {
            self.error = "The model's transcription could not be added as a track: \(error.localizedDescription)"
            try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
            return
        }
        finishing = "Keeping the model's output…"
        // Kept for training pairs; a failure here never blocks the track.
        let keep = KeptTrackRun(piece: out, decoded: transcriber.decodedURL(for: out), transcription: document.localFileURL,
                                transcriptionID: document.localFileURL == nil ? document.summary.id : nil,
                                track: added.index, phrases: added.phrases, audio: transcriber.audioURL,
                                audioID: document.summary.audioID, provenance: transcriber.provenance,
                                phraseDivisions: divisions, title: document.summary.title)
        await Task.detached(priority: .userInitiated) {
            try? keep.save()
            try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
        }.value
        if let divideError { error = divideError; return }
        dismiss()
    }

    /// ModelOutputStore.save's arguments, carried to a background task.
    private struct KeptTrackRun: @unchecked Sendable {
        let piece: URL, decoded: URL, transcription: URL?, transcriptionID: String?, track: Int, phrases: Data
        let audio: URL?, audioID: String?, provenance: [String: Any], phraseDivisions: [Double], title: String
        func save() throws {
            try ModelOutputStore.save(piece: piece, decoded: decoded, transcription: transcription, transcriptionID: transcriptionID,
                                      track: track, importedTrack: phrases, audio: audio, audioID: audioID,
                                      provenance: provenance, phraseDivisions: phraseDivisions, title: title)
        }
    }
}
#endif
