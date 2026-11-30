// "Edit Tradition…": the transcription tradition of an open piece (PROP-7 `system.phonology`).
// Editors only. Any tradition can be chosen, or none (back to the Hindustani default). A switch
// that would remove a vocal track's phonemes says what goes and asks first: keep a copy, then
// switch; switch and remove them; or cancel (Raymond, 2026-11-15). Undo brings them back.

import SwiftUI
import IDTAPCore

struct TraditionSheet: View {
    @Bindable var document: DocumentSession
    @Environment(\.dismiss) private var dismiss

    /// Not set (nil) or a tradition.
    @State private var choice: Tradition?
    @State private var error: String?

    private var model: Piece? { document.piece?.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tradition").font(.title3.weight(.semibold))
            if let model {
                if model.tradition == nil {
                    Text("This piece names the phoneme set “\(TranscriptionSystem.phonology(model.system))”, which this app doesn't know.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Picker("Tradition", selection: $choice) {
                    Text("Not set (Hindustani by default)" + (isCurrent(nil, model) ? " (current)" : "")).tag(Tradition?.none)
                    ForEach(Tradition.allCases) { t in
                        Text(t.label + (isCurrent(t, model) ? " (current)" : "")).tag(Tradition?.some(t))
                    }
                }
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #endif
                Text(note(model)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let cost = model.traditionChangeCost(to: choice)
                if !cost.isFree {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Switching removes phonemes").font(.callout.weight(.semibold))
                            Text("\(cost.summary). \(choiceLabel) can't use them, so they are removed from the vocal tracks. Pitches, phrases and labels stay. Undo (⌘Z) brings them back.")
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.1)))
                }
                Text("Pitch is still described with a raga in every tradition for now. Syllables are edited in the Syllables panel (the speech-bubble button in the control bar, or Edit Syllable… in a note's menu), in every tradition.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let model, !model.traditionChangeCost(to: choice).isFree {
                    Button("Switch and Remove Them", role: .destructive) { apply(copyFirst: false) }
                    Button("Keep a Copy, Then Switch") { apply(copyFirst: true) }
                        .keyboardShortcut(.defaultAction)
                        .help("Saves the transcription as it is now to Local Transcriptions (without its recording), then switches this one")
                } else {
                    Button("Apply") { apply(copyFirst: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.map { isCurrent(choice, $0) } ?? true)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { if let model { choice = model.namesTradition ? model.tradition : nil } }
    }

    private var choiceLabel: String { choice?.label ?? "Hindustani" }

    private func isCurrent(_ c: Tradition?, _ m: Piece) -> Bool {
        guard let c else { return !m.namesTradition }
        return m.namesTradition && m.tradition == c
    }

    private func note(_ m: Piece) -> String {
        if isCurrent(choice, m) { return "This is the piece's tradition." }
        switch choice {
        case nil:
            return "The piece won't name a tradition; it reads as Hindustani, as older pieces do. You can set one again at any time."
        case .hindustani?:
            return "Names Hindustani explicitly, so the next save also writes the syllables made from the vowels and consonants. You can unset it again."
        case let t?:
            return "The piece will use the \(t.label) phoneme set. You can change it again later."
        }
    }

    private func apply(copyFirst: Bool) {
        guard let m = model else { return }
        if copyFirst {
            let from = m.namesTradition ? (m.tradition?.label ?? TranscriptionSystem.phonology(m.system)) : "Hindustani"
            let title = "\(document.summary.title) (\(from) copy)"
            do { try LocalLibrary.saveCopy(of: m, title: title) }
            catch { self.error = "Couldn't keep a copy, so nothing changed: \(error.localizedDescription)"; return }
            document.lastEditMessage = "Kept a copy in Local Transcriptions: “\(title)”"
        }
        let t = choice
        document.applyEdit("Tradition") { try $0.setTradition(t, clearingPhonemes: true) }
        dismiss()
    }
}
