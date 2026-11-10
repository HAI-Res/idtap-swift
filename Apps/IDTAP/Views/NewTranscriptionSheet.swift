import SwiftUI
import IDTAPAPI
import IDTAPCore
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// "New Transcription…": a new, empty transcription on this Mac (it can be uploaded to
/// swara.studio later), optionally with a recording from this Mac, which also sets its length.
/// With a vocal recording it can instead start from the trajectory model's transcription of it
/// ("Transcribe Recording…"; docs/model-integration.md).
struct NewTranscriptionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var raga = "Yaman"
    @State private var ragaNames: [String] = []
    @State private var instrument: Instrument = .vocalM
    @State private var sa: Double = 220
    @State private var minutes: Double = 1
    @State private var recording: URL?
    @State private var recordingSeconds: Double?
    @State private var error: String?
    #if os(macOS)
    @State private var transcribe = false
    @State private var estimateSa = true
    @State private var transcriber = ModelTranscriber()
    #endif

    private var isVocal: Bool { instrument == .vocalM || instrument == .vocalF }
    #if os(macOS)
    private var willTranscribe: Bool { transcribe && recording != nil && isVocal }
    #else
    private var willTranscribe: Bool { false }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Transcription").font(.title3.weight(.semibold))
            Form {
                TextField("Title", text: $title, prompt: Text("e.g. Yaman ālāp, take 2"))
                HStack {
                    TextField("Raga", text: $raga)
                    if !ragaNames.isEmpty {
                        Menu("Choose") {
                            ForEach(ragaNames, id: \.self) { name in Button(name) { raga = name } }
                        }
                        .fixedSize()
                    }
                }
                Picker("Instrument", selection: $instrument) {
                    ForEach(Instrument.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                #if os(macOS)
                LabeledContent("Sa (Hz)") {
                    HStack {
                        if willTranscribe {
                            Toggle("Estimate from the recording", isOn: $estimateSa).fixedSize()
                        }
                        if !(willTranscribe && estimateSa) { number(sa, 50...1000, 1, "%.1f") { sa = $0 } }
                    }
                }
                #endif
                LabeledContent("Recording") {
                    HStack {
                        if let recording {
                            Text(recording.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if let s = recordingSeconds { Text(clock(s)).foregroundStyle(.secondary).monospacedDigit() }
                            Button("Remove") { self.recording = nil; recordingSeconds = nil }
                        } else {
                            Text("None").foregroundStyle(.secondary)
                        }
                        Button(recording == nil ? "Choose Audio File…" : "Change…") { chooseRecording() }
                    }
                }
                if recording == nil {
                    #if os(macOS)
                    LabeledContent("Length (minutes)") { number(minutes, 0.1...240, 0.5, "%.1f") { minutes = $0 } }
                    #endif
                }
                #if os(macOS)
                Toggle(isOn: $transcribe) {
                    Text("Transcribe the recording with the model")
                    Text(transcribeHint).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("transcribe-with-model")
                .disabled(transcriber.isRunning)
                .help("Runs the trajectory model (rg_world_tx, greedy decoding) on this Mac and starts the transcription from its result.")
                #endif
            }
            .formStyle(.grouped)
            .disabled(isBusy)
            Text(recording == nil
                 ? "Without a recording it is as long as you say; add one later from the inspector (Recording ▸ Add Recording…)."
                 : "The transcription is as long as the recording.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            #if os(macOS)
            if transcriber.isRunning {
                VStack(alignment: .leading, spacing: 4) {
                    if transcriber.total > 0 {
                        ProgressView(value: Double(transcriber.done), total: Double(transcriber.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(transcriber.phase + (transcriber.tonicHz.map { String(format: "  Sa %.1f Hz", $0) } ?? "")
                         + (transcriber.humHz.first.map { String(format: "  hum %.0f Hz removed", $0) } ?? ""))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            #endif
            HStack {
                Text("Saved on this Mac. Upload it to swara.studio from the library when you like.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }
                    .keyboardShortcut(.cancelAction)
                Button(willTranscribe ? "Transcribe" : "Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy || title.trimmingCharacters(in: .whitespaces).isEmpty || raga.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(isBusy)
        .task { ragaNames = await model.ragaNames() }
        #if os(macOS)
        .onAppear {
            // File ▸ Transcribe Recording…: the model box ticked, a vocal instrument, and the file panel up.
            if window.newTranscriptionWithModel {
                window.newTranscriptionWithModel = false
                transcribe = true          // (onChange below brings up the file panel)
            }
        }
        // The switch always works. On: a vocal instrument, and a recording (the file panel, when
        // there is none yet; cancelling it turns the switch back off).
        .onChange(of: transcribe) { _, on in
            guard on else { return }
            if !isVocal { instrument = .vocalM }
            // (not under IDTAP_TRANSCRIBE_TEST: a modal panel would wait for a person)
            if recording == nil && ProcessInfo.processInfo.environment["IDTAP_TRANSCRIBE_TEST"] == nil {
                DispatchQueue.main.async {
                    chooseRecording()
                    if recording == nil { transcribe = false }
                }
            }
        }
        // Off again when what it needs goes: the recording removed, or a non-vocal instrument.
        .onChange(of: recording) { _, rec in if rec == nil { transcribe = false } }
        .onChange(of: instrument) { _, _ in if !isVocal { transcribe = false } }
        .onChange(of: transcriber.state) { _, state in transcriberChanged(state) }
        .onDisappear { transcriber.cancel() }
        #endif
    }

    private var isBusy: Bool {
        #if os(macOS)
        transcriber.isRunning
        #else
        false
        #endif
    }

    #if os(macOS)
    private var transcribeHint: String {
        if recording == nil { return "Turn it on to choose a vocal recording." }
        if !isVocal { return "For Vocal (M) or Vocal (F) recordings." }
        if let s = recordingSeconds { return "About \(max(1, Int((s * 0.6 / 60).rounded(.up)))) min on this Mac. Solo voice works best." }
        return "About half a minute per minute of singing. Solo voice works best."
    }

    private func transcriberChanged(_ state: ModelTranscriber.State) {
        switch state {
        case .finished(let out):
            defer { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
            do { _ = try ModelTranscriber.dividePhrases(file: out, at: transcriber.phraseDivisions) }
            catch { self.error = "Transcribed, but it could not be divided into phrases: \(error.localizedDescription)" }
            let result = model.local.importFiles([out])
            guard let item = result.imported.first else {
                error = "The model's transcription could not be added: " + result.errors.joined(separator: "; ")
                return
            }
            do {
                if let recording { try model.local.attachRecording(recording, to: item.url) }
            } catch {
                self.error = "Transcribed, but the recording could not be attached: \(error.localizedDescription)"
            }
            model.local.reload()
            let summary = model.local.items.first { $0.url == item.url }?.summary ?? item.summary
            model.librarySource = .local
            dismiss()
            Task { await window.open(summary) }
        case .failed(let message):
            error = message
        case .cancelled, .idle, .running:
            break
        }
    }
    #endif

    private func cancel() {
        #if os(macOS)
        if transcriber.isRunning { transcriber.cancel(); return }
        #endif
        dismiss()
    }

    private func chooseRecording() {
        #if os(macOS)
        guard let url = RecordingPicker.choose() else { return }
        recording = url
        recordingSeconds = MediaLoaders.recordingDuration(of: url)
        if title.trimmingCharacters(in: .whitespaces).isEmpty { title = url.deletingPathExtension().lastPathComponent }
        #endif
    }

    private func create() {
        error = nil
        #if os(macOS)
        if willTranscribe, let recording {
            transcriber.start(audio: recording, title: title.trimmingCharacters(in: .whitespaces),
                              raga: raga.trimmingCharacters(in: .whitespaces), female: instrument == .vocalF,
                              tonic: estimateSa ? nil : sa)
            return
        }
        #endif
        do {
            let item = try model.local.createTranscription(
                title: title.trimmingCharacters(in: .whitespaces), ragaName: raga.trimmingCharacters(in: .whitespaces),
                fundamental: sa, instrument: instrument, duration: minutes * 60, recording: recording)
            model.librarySource = .local
            dismiss()
            Task { await window.open(item.summary) }
        } catch {
            self.error = "Could not create it: \(error.localizedDescription)"
        }
    }

    #if os(macOS)
    /// A typeable, scrollable number with ± arrows, in the form's value column.
    private func number(_ value: Double, _ range: ClosedRange<Double>, _ step: Double, _ format: String,
                        _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 6) {
            NumberField(value: value, range: range, step: step, format: format, onChange: set).frame(width: 72)
            Stepper("", value: Binding(get: { value }, set: set), in: range, step: step).labelsHidden()
        }
    }
    #endif

    private func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

#if os(macOS)
/// The audio file panel ("Add Recording…", and the new-transcription sheet).
enum RecordingPicker {
    @MainActor static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Recording"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
#endif
