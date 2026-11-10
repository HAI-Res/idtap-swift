import SwiftUI
import IDTAPAPI

/// "From swara.studio…" in New Transcription: the recordings on swara.studio this account can
/// open, searchable by title, singer and raga. Choosing one returns it.
struct ServerRecordingPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onChoose: (RecordingSummary) -> Void

    @State private var recordings: [RecordingSummary] = []
    @State private var query = ""
    @State private var selection: RecordingSummary.ID?
    @State private var loading = true
    @State private var error: String?

    private var shown: [RecordingSummary] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return recordings }
        return recordings.filter { r in
            let hay = ([r.title, Self.singer(r), r.parentTitle ?? ""] + r.raagNames + r.musicians.map(\.name)).joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recording on swara.studio").font(.title3.weight(.semibold))
            TextField("Search title, singer, raga", text: $query).textFieldStyle(.roundedBorder)
            Group {
                if loading {
                    ProgressView("Loading recordings…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(shown, selection: $selection) {
                        TableColumn("Title") { Text($0.title.trimmingCharacters(in: .whitespaces)).lineLimit(1) }
                        TableColumn("Singer") { Text(Self.singer($0)).lineLimit(1) }.width(min: 80, ideal: 130)
                        TableColumn("Raga") { Text($0.raagNames.joined(separator: ", ")).lineLimit(1) }.width(min: 60, ideal: 100)
                        TableColumn("Length") { Text($0.duration.map(clock) ?? "").monospacedDigit() }.width(56)
                    }
                    .contextMenu(forSelectionType: RecordingSummary.ID.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let r = recordings.first(where: { $0.id == id }) { choose(r) }
                    }
                }
            }
            .frame(minHeight: 320)
            HStack {
                Text("\(shown.count) of \(recordings.count) recordings you can open").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose") { if let r = recordings.first(where: { $0.id == selection }) { choose(r) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
        .task {
            do { recordings = try await model.viewableRecordings() }
            catch { self.error = model.user == nil ? "Sign in to swara.studio first (File ▸ Sign In…)." : "Could not load the recordings: \(error.localizedDescription)" }
            loading = false
        }
    }

    /// Some documents store a missing soloist as the text "undefined" or "null".
    static func singer(_ r: RecordingSummary) -> String {
        let s = r.soloist?.trimmingCharacters(in: .whitespaces) ?? ""
        return ["undefined", "null"].contains(s.lowercased()) ? "" : s
    }

    private func choose(_ r: RecordingSummary) {
        onChoose(r)
        dismiss()
    }

    private func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
