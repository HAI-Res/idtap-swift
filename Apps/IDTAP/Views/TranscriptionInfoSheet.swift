import SwiftUI
import IDTAPCore

/// File ▸ Transcription Info… (⌘I, #18): the labels of the whole transcription — its title,
/// who sings, and where it was recorded — edited together as one undoable edit (⌘S saves it).
/// The window title shows them as "Raga · Singer · Location".
struct TranscriptionInfoSheet: View {
    struct Info: Equatable { var title = "", singer = "", location = "" }
    let initial: Info
    let canChange: Bool
    let apply: (Info) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var singer = ""
    @State private var location = ""

    /// The open transcription: one undoable edit, saved with ⌘S.
    init(document: DocumentSession) {
        initial = Info(title: document.displayTitle, singer: document.singer, location: document.location)
        canChange = document.canSave
        apply = { document.setInfo(title: $0.title, singer: $0.singer, location: $0.location) }
    }

    /// Any transcription, e.g. a file in the library (written at once).
    init(initial: Info, canChange: Bool, apply: @escaping (Info) -> Void) {
        self.initial = initial; self.canChange = canChange; self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Transcription Info").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Title").gridColumnAlignment(.trailing)
                    TextField("Title", text: $title).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Singer")
                    SuggestingField(placeholder: "Who sings", text: $singer, known: LocalLibrary.singers())
                }
                GridRow {
                    Text("Location")
                    SuggestingField(placeholder: "Room, mic or source", text: $location, known: LocalLibrary.locations())
                }
            }
            .disabled(!canChange)
            Text(canChange
                 ? "Transcriptions with the same singer share a voice made from all their recordings; tilt and vocal-tract scale come from that singer's recordings at the same location."
                 : "This transcription is read-only for you.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") {
                    apply(Info(title: title, singer: singer, location: location))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canChange || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            title = initial.title
            singer = initial.singer
            location = initial.location
        }
    }
}

/// A text field with a menu of the names already used on this Mac.
private struct SuggestingField: View {
    let placeholder: String
    @Binding var text: String
    let known: [String]

    var body: some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder)
            if !known.isEmpty {
                Menu {
                    ForEach(known, id: \.self) { name in Button(name) { text = name } }
                } label: { Image(systemName: "chevron.down") }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden).fixedSize()
                .help("One already used on this Mac")
            }
        }
    }
}
