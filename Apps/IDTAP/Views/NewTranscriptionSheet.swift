import SwiftUI
import IDTAPAPI
import IDTAPCore
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// "New Transcription…": a new, empty transcription on this Mac (it can be uploaded to
/// swara.studio later), optionally with a recording from this Mac, which also sets its length.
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
                LabeledContent("Sa (Hz)") { number(sa, 50...1000, 1, "%.1f") { sa = $0 } }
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
            }
            .formStyle(.grouped)
            Text(recording == nil
                 ? "Without a recording it is as long as you say; add one later from the inspector (Recording ▸ Add Recording…)."
                 : "The transcription is as long as the recording.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Text("Saved on this Mac. Upload it to swara.studio from the library when you like.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || raga.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { ragaNames = await model.ragaNames() }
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
