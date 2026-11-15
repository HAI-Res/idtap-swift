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
    @State private var tradition: Tradition = .hindustani
    @State private var sa: Double = 220
    @State private var minutes: Double = 1
    @State private var recording: URL?
    @State private var recordingSeconds: Double?
    /// A recording already on swara.studio, instead of a file from this Mac: the transcription
    /// names it (audioID) and opens with the server's recording, spectrogram and melograph.
    @State private var serverRecording: RecordingSummary?
    @State private var showServerPicker = false
    @State private var downloading = false
    @State private var downloadProgress = 0.0
    @State private var error: String?
    #if os(macOS)
    @State private var transcribe = false
    @State private var estimateSa = true
    @State private var transcriber = ModelTranscriber()
    /// After the model is done: dividing, keeping its output and copying the recording, off the
    /// main thread (a long recording is a few hundred MB). The step under way, or nil.
    @State private var finishing: String?
    #endif

    private var isVocal: Bool { instrument == .vocalM || instrument == .vocalF }
    #if os(macOS)
    private var hasRecording: Bool { recording != nil || serverRecording != nil }
    /// The model runs for every tradition (Raymond, 2026-11-15); it writes Hindi vowels, which
    /// only a Hindustani transcription keeps.
    private var willTranscribe: Bool { transcribe && hasRecording && isVocal }
    #else
    private var willTranscribe: Bool { false }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Transcription").font(.title3.weight(.semibold))
            Form {
                TextField("Title", text: $title, prompt: Text("e.g. Yaman ālāp, take 2"))
                Picker("Tradition", selection: $tradition) {
                    ForEach(Tradition.allCases) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("tradition")
                HStack {
                    TextField(tradition == .hindustani ? "Raga" : "Tuning (raga)", text: $raga)
                    if !ragaNames.isEmpty {
                        Menu("Choose") {
                            ForEach(ragaNames, id: \.self) { name in Button(name) { raga = name } }
                        }
                        .fixedSize()
                    }
                }
                if tradition != .hindustani {
                    Text("Pitch is still described with a raga for now; other pitch systems come later. "
                         + "Syllables are edited on swara.studio for now.")
                        .font(.caption).foregroundStyle(.secondary)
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
                        } else if let r = serverRecording {
                            Label(r.title, systemImage: "cloud").lineLimit(1).truncationMode(.middle)
                                .help("On swara.studio: \(r.title)" + (r.soloist.map { ", \($0)" } ?? ""))
                            if let s = r.duration { Text(clock(s)).foregroundStyle(.secondary).monospacedDigit() }
                            Button("Remove") { serverRecording = nil; recordingSeconds = nil }
                        } else {
                            Text("None").foregroundStyle(.secondary)
                        }
                        Button(recording == nil ? "Choose Audio File…" : "Change…") { chooseRecording() }
                        Button("From swara.studio…") { showServerPicker = true }
                            .help("A recording already on swara.studio (sign in first)")
                    }
                }
                if !hasRecording {
                    #if os(macOS)
                    LabeledContent("Length (minutes)") { number(minutes, 0.1...240, 0.5, "%.1f") { minutes = $0 } }
                    #endif
                }
                #if os(macOS)
                Toggle(isOn: $transcribe) {
                    Text("Transcribe the recording with the model")
                    Text(tradition == .hindustani || !hasRecording || !isVocal ? transcribeHint
                         : transcribeHint + " The model's vowels are Hindi, so a \(tradition.label) transcription gets its pitches only.")
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("transcribe-with-model")
                .disabled(transcriber.isRunning)
                .help("Runs the trajectory model (rg_world_tx, greedy decoding) on this Mac and starts the transcription from its result.")
                #endif
            }
            .formStyle(.grouped)
            .disabled(isBusy)
            Text(!hasRecording
                 ? "Without a recording it is as long as you say; add one later from the inspector (Recording ▸ Add Recording…)."
                 : "The transcription is as long as the recording.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            #if os(macOS)
            if downloading {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: downloadProgress)
                    Text("Downloading the recording from swara.studio…").font(.caption).foregroundStyle(.secondary)
                }
            }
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
            if let finishing {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView().progressViewStyle(.linear)
                    Text(finishing).font(.caption).foregroundStyle(.secondary)
                }
            }
            #endif
            HStack {
                Text("Saved on this Mac. Upload it to swara.studio from the library when you like.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isFinishing)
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
            if !hasRecording && !Self.scripted {
                DispatchQueue.main.async {
                    chooseRecording()
                    if !hasRecording { transcribe = false }
                }
            }
        }
        // Off again when what it needs goes: the recording removed, or a non-vocal instrument.
        .onChange(of: hasRecording) { _, has in if !has { transcribe = false } }
        .sheet(isPresented: $showServerPicker) { ServerRecordingPicker { chooseServer($0) } }
        .onChange(of: instrument) { _, _ in if !isVocal { transcribe = false } }
        .onChange(of: transcriber.state) { _, state in transcriberChanged(state) }
        .onDisappear { transcriber.cancel() }
        #endif
    }

    private var isBusy: Bool {
        #if os(macOS)
        transcriber.isRunning || downloading || isFinishing
        #else
        false
        #endif
    }

    /// Under IDTAP_TRANSCRIBE_TEST (Debug builds only) the sheet skips its file panel.
    private static var scripted: Bool {
        #if DEBUG || IDTAP_TEST_HOOKS
        ProcessInfo.processInfo.environment["IDTAP_TRANSCRIBE_TEST"] != nil
        #else
        false
        #endif
    }

    private var isFinishing: Bool {
        #if os(macOS)
        finishing != nil
        #else
        false
        #endif
    }

    #if os(macOS)
    private var transcribeHint: String {
        if !hasRecording { return "Turn it on to choose a vocal recording." }
        if !isVocal { return "For Vocal (M) or Vocal (F) recordings." }
        if let s = recordingSeconds { return "About \(max(1, Int((s * 0.6 / 60).rounded(.up)))) min on this Mac. Solo voice works best." }
        return "About half a minute per minute of singing. Solo voice works best."
    }

    private func transcriberChanged(_ state: ModelTranscriber.State) {
        switch state {
        case .finished(let out):
            Task { await finish(out) }
        case .failed(let message):
            error = message
        case .cancelled, .idle, .running:
            break
        }
    }
    #endif

    /// The model's transcription into the library: divided at its pauses, its original output
    /// kept (ModelOutputStore), the recording copied beside it, then opened. The file work runs
    /// off the main thread; SHA-1 and copy of a long recording take seconds.
    private func finish(_ out: URL) async {
        finishing = "Dividing into phrases…"
        defer { finishing = nil }
        let divisions = transcriber.phraseDivisions, audioID = serverRecording?.id
        let divideError = await Task.detached(priority: .userInitiated) { () -> String? in
            var problem: String?
            do { _ = try ModelTranscriber.dividePhrases(file: out, at: divisions) }
            catch { problem = "Transcribed, but it could not be divided into phrases: \(error.localizedDescription)" }
            if let audioID,                               // name the swara.studio recording it was made from
               let data = try? Data(contentsOf: out), var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                obj["audioID"] = audioID
                try? JSONSerialization.data(withJSONObject: obj).write(to: out, options: .atomic)
            }
            return problem
        }.value
        if let divideError { error = divideError }
        let result = model.local.importFiles([out])
        guard let item = result.imported.first else {
            try? FileManager.default.removeItem(at: out.deletingLastPathComponent())
            error = "The model's transcription could not be added: " + result.errors.joined(separator: "; ")
            return
        }
        finishing = recording == nil ? "Keeping the model's output…" : "Copying the recording…"
        // Keep the model's original output, unchanged by later edits, for training pairs
        // (ModelOutputStore). Invisible in the app; a failure here never blocks the transcription.
        let keep = KeptRun(piece: out, decoded: transcriber.decodedURL(for: out), transcription: item.url,
                           audio: transcriber.audioURL, audioID: audioID, provenance: transcriber.provenance,
                           phraseDivisions: divisions, title: title.trimmingCharacters(in: .whitespaces))
        let recording = self.recording, tradition = self.tradition
        let attachError = await Task.detached(priority: .userInitiated) { () -> String? in
            try? keep.save()
            // The kept model output stays as the model wrote it; the transcription takes the
            // chosen tradition, leaving out the Hindi vowels another tradition can't use.
            var problem: String?
            if tradition != .hindustani {
                do { try LocalLibrary.setTradition(tradition, file: item.url) } catch {
                    problem = "Transcribed, but it could not be set to \(tradition.label): \(error.localizedDescription)"
                }
            }
            defer { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
            do {
                if let recording { _ = try LocalLibrary.attachRecording(recording, toFile: item.url) }
            } catch {
                return "Transcribed, but the recording could not be attached: \(error.localizedDescription)"
            }
            return problem
        }.value
        if let attachError { error = attachError }
        model.local.reload()
        let summary = model.local.items.first { $0.url == item.url }?.summary ?? item.summary
        model.librarySource = .local
        dismiss()
        Task { await window.open(summary) }
    }

    /// ModelOutputStore.save's arguments, carried to a background task. The provenance is the
    /// helper's parsed JSON (plain values), only read there.
    private struct KeptRun: @unchecked Sendable {
        let piece: URL, decoded: URL, transcription: URL, audio: URL?, audioID: String?
        let provenance: [String: Any], phraseDivisions: [Double], title: String
        func save() throws {
            try ModelOutputStore.save(piece: piece, decoded: decoded, transcription: transcription, audio: audio, audioID: audioID,
                                      provenance: provenance, phraseDivisions: phraseDivisions, title: title)
        }
    }

    private func cancel() {
        #if os(macOS)
        if transcriber.isRunning { transcriber.cancel(); return }
        #endif
        dismiss()
    }

    private func chooseRecording() {
        #if os(macOS)
        guard let url = RecordingPicker.choose() else { return }
        // The title follows the recording while it is still the previous one's name (or empty), so
        // changing the file can't leave a transcription named after a different recording.
        let previous = recording?.deletingPathExtension().lastPathComponent ?? serverRecording?.title
        let current = title.trimmingCharacters(in: .whitespaces)
        if current.isEmpty || current == previous { title = url.deletingPathExtension().lastPathComponent }
        recording = url
        serverRecording = nil
        recordingSeconds = MediaLoaders.recordingDuration(of: url)
        #endif
    }

    /// A recording on swara.studio: it fills in what its metadata knows (title, raga, Sa when a
    /// person verified it, a vocal instrument).
    private func chooseServer(_ r: RecordingSummary) {
        let previous = recording?.deletingPathExtension().lastPathComponent ?? serverRecording?.title
        let current = title.trimmingCharacters(in: .whitespaces)
        if current.isEmpty || current == previous { title = r.title }
        recording = nil
        serverRecording = r
        recordingSeconds = r.duration
        if let name = r.raagNames.first, !name.isEmpty { raga = name }
        if let hz = r.saEstimate, hz > 0 {
            sa = hz
            #if os(macOS)
            if r.saVerified { estimateSa = false }
            #endif
        }
        if let inst = r.soloInstrument, let i = Instrument(rawValue: inst) { instrument = i }
    }

    private func create() {
        error = nil
        #if os(macOS)
        if willTranscribe, let r = serverRecording {
            // The model needs the audio on this Mac: the media cache keeps it (as the editor does).
            downloading = true
            downloadProgress = 0
            Task {
                do {
                    let url = try await model.recordingAudio(id: r.id) { p in Task { @MainActor in downloadProgress = p } }
                    downloading = false
                    transcriber.start(audio: url, title: title.trimmingCharacters(in: .whitespaces),
                                      raga: raga.trimmingCharacters(in: .whitespaces), female: instrument == .vocalF,
                                      tonic: estimateSa ? nil : sa)
                } catch {
                    downloading = false
                    self.error = "Could not download the recording: \(error.localizedDescription)"
                }
            }
            return
        }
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
                fundamental: sa, instrument: instrument, duration: serverRecording?.duration ?? minutes * 60,
                recording: recording, audioID: serverRecording?.id, tradition: tradition)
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
