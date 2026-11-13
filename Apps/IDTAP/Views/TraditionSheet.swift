// "Edit Tradition…": the transcription tradition of an open piece (PROP-7 `system.phonology`).
// Editors only. A switch the piece's phonemes would not survive is refused with the reason;
// there is no removing a tradition. Syllables themselves are edited on swara.studio for now.

import SwiftUI
import IDTAPCore

struct TraditionSheet: View {
    @Bindable var document: DocumentSession
    @Environment(\.dismiss) private var dismiss
    @State private var choice: Tradition = .hindustani

    private var model: Piece? { document.piece?.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tradition").font(.title3.weight(.semibold))
            if let model {
                if model.tradition == nil {
                    Text("This piece names the phoneme set “\(TranscriptionSystem.phonology(model.system))”, which this app does not know. It can't be changed here.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Tradition", selection: $choice) {
                        ForEach(Tradition.allCases) { t in
                            Text(t.label + (t == current(model) ? " (current)" : "")).tag(t)
                        }
                    }
                    #if os(macOS)
                    .pickerStyle(.radioGroup)
                    #endif
                    Text(note(model)).font(.caption).foregroundStyle(refusal(model) == nil ? Color.secondary : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Pitch is still described with a raga in every tradition for now. Syllables are edited on swara.studio for now.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    let t = choice
                    document.applyEdit("Tradition") { try $0.setTradition(t) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.map { !canApply($0) } ?? true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { if let model { choice = current(model) } }
    }

    private func current(_ m: Piece) -> Tradition { m.tradition ?? .hindustani }

    private func refusal(_ m: Piece) -> String? { m.traditionChangeRefusal(to: choice) }

    /// Applying changes something: a different pack, or Hindustani made explicit.
    private func canApply(_ m: Piece) -> Bool {
        guard m.tradition != nil, refusal(m) == nil else { return false }
        return choice != current(m) || m.system == nil
    }

    private func note(_ m: Piece) -> String {
        if let r = refusal(m) { return "Can't switch: \(r)" }
        if choice == current(m) {
            return m.system == nil
                ? "Hindustani is the default. Applying names it explicitly, so the next save also writes the syllables healed from the vowels and consonants. It can't be undone after saving; a piece that names its tradition keeps one."
                : "This is the piece's tradition."
        }
        return "The piece will use the \(choice.label) phoneme set. A tradition can't be removed once it is saved."
    }
}
