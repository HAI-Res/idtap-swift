import SwiftUI

/// Edit ▸ Edit History…: every edit of this session, oldest first, newest at the bottom. Click
/// a row to go back (or forward) to just after that edit; "Opened" is as far back as the
/// history goes (the last `DocumentSession.undoLimit` edits). Edits after the current one stay
/// listed, greyed, until a new edit replaces them, as with redo.
struct EditHistoryView: View {
    @Bindable var document: DocumentSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let h = document.history
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit History").font(.headline)
            ScrollViewReader { proxy in
                List {
                    row(label: h.steps.count >= DocumentSession.undoLimit ? "Earliest kept" : "Opened",
                        date: nil, position: 0, current: h.position)
                    ForEach(Array(h.steps.enumerated()), id: \.offset) { i, step in
                        row(label: step.label, date: step.date, position: i + 1, current: h.position)
                    }
                }
                .frame(minWidth: 360, minHeight: 320)
                .onAppear { proxy.scrollTo(h.position, anchor: .center) }
            }
            HStack {
                Text("\(h.position) of \(h.steps.count) edits applied · keeps the last \(DocumentSession.undoLimit)")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }

    private func row(label: String, date: Date?, position: Int, current: Int) -> some View {
        HStack {
            Image(systemName: position == current ? "arrowtriangle.right.fill" : "circle.fill")
                .font(.system(size: position == current ? 9 : 4))
                .frame(width: 12)
            Text(label)
            Spacer()
            if let date { Text(date, style: .time).foregroundStyle(.secondary) }
        }
        .foregroundStyle(position > current ? .secondary : .primary)
        .fontWeight(position == current ? .semibold : .regular)
        .contentShape(Rectangle())
        .onTapGesture { document.goToHistory(position: position) }
        .id(position)
    }
}
