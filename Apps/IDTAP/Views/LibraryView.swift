import SwiftUI
import IDTAPAPI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var renameTarget: TranscriptionSummary?
    @State private var cloneTarget: TranscriptionSummary?
    @State private var deleteTarget: TranscriptionSummary?
    @State private var newTitle = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("IDTAP").font(.title2.weight(.semibold))
                Spacer()
                if let user = model.user {
                    Text(user.name ?? user.email ?? user.uid).foregroundStyle(.secondary)
                    Button("Sign out") { Task { await model.requestSignOut() } }
                } else {
                    Button(model.isSigningIn ? "Signing in…" : "Sign in with Google") {
                        Task { await model.signIn() }
                    }
                    .disabled(model.isSigningIn)
                }
            }
            .padding(12)
            Divider()
            if !model.recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Label("Recent", systemImage: "clock").foregroundStyle(.secondary)
                        ForEach(model.recent.prefix(6)) { s in
                            Button { Task { await model.open(s) } } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).lineLimit(1)
                                    if let raga = s.ragaName { Text(raga).font(.caption).foregroundStyle(.secondary) }
                                }
                                .frame(maxWidth: 200, alignment: .leading)
                            }
                            .help("Open \(s.title)")
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                Divider()
            }
            if model.user == nil {
                VStack(spacing: 16) {
                    ContentUnavailableView("Sign in to see transcriptions",
                                           systemImage: "person.crop.circle",
                                           description: Text("Your browser opens for Google sign-in; the app receives a session from swara.studio."))
                    Button("Open demo piece (synthetic sitar, no recording)") {
                        Task { await model.open(DemoPiece.summary) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    TextField("Filter by title, raga, instrument", text: $model.libraryFilter)
                        .textFieldStyle(.roundedBorder)
                    Button("Refresh") { Task { await model.refreshLibrary() } }
                        .disabled(model.isLoadingLibrary)
                    if model.libraryFromCache { Text("offline copy").foregroundStyle(.secondary) }
                }
                .padding(12)
                libraryTable
            }
        }
        .task {
            if model.user == nil { await model.restoreSession() }
            else if model.library.isEmpty { await model.refreshLibrary() }
            await model.loadEditableCollections()
        }
        .alert("Rename transcription", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Rename") { if let t = renameTarget { Task { await model.rename(t, title: newTitle) } }; renameTarget = nil }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .alert("Clone transcription", isPresented: Binding(get: { cloneTarget != nil }, set: { if !$0 { cloneTarget = nil } })) {
            TextField("Title of the copy", text: $newTitle)
            Button("Clone") { if let t = cloneTarget { Task { await model.clone(t, title: newTitle) } }; cloneTarget = nil }
            Button("Cancel", role: .cancel) { cloneTarget = nil }
        } message: { Text("The copy is private and owned by you.") }
        .alert("Delete transcription?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("Delete", role: .destructive) { if let t = deleteTarget { Task { await model.delete(t) } }; deleteTarget = nil }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: { Text(deleteTarget.map { "“\($0.title)” will be removed from the server. This cannot be undone." } ?? "") }
    }

    @ViewBuilder
    private func rowMenu(_ row: TranscriptionSummary) -> some View {
        Button("Open") { Task { await model.open(row) } }
        Button("Clone…") { newTitle = row.title + " (copy)"; cloneTarget = row }
        if row.canEdit {
            Button("Rename…") { newTitle = row.title; renameTarget = row }
        }
        if model.isOwner(row) {
            Divider()
            Button("Make Publicly Viewable") { Task { await model.setPublicView(row, true) } }
            Button("Make Private") { Task { await model.setPublicView(row, false) } }
            Button("Delete…", role: .destructive) { deleteTarget = row }
        }
        if !model.editableCollections.isEmpty {
            Divider()
            Menu("Add to Collection") {
                ForEach(model.editableCollections) { c in
                    Button(c.title) { Task { await model.add(row, toCollection: c) } }
                }
            }
        }
    }

    @ViewBuilder
    private var libraryTable: some View {
        #if os(macOS)
        Table(model.filteredLibrary) {
            TableColumn("Title") { row in
                Button(row.title) { Task { await model.open(row) } }
                    .buttonStyle(.plain)
                    .contextMenu { rowMenu(row) }
            }
            TableColumn("Raga") { Text($0.ragaName ?? "") }
            TableColumn("Instrumentation") { Text($0.instrumentation.joined(separator: ", ")) }
            TableColumn("Modified") { row in
                Text(row.dateModified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
            }
            TableColumn("Edit") { row in Text(row.canEdit ? "yes" : "") }
        }
        #else
        List(model.filteredLibrary) { row in
            Button {
                Task { await model.open(row) }
            } label: {
                VStack(alignment: .leading) {
                    Text(row.title)
                    Text([row.ragaName, row.instrumentation.joined(separator: ", ")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        #endif
    }
}
