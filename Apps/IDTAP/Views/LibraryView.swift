import SwiftUI
import IDTAPAPI

struct LibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("IDTAP").font(.title2.weight(.semibold))
                Spacer()
                if let user = model.user {
                    Text(user.name ?? user.email ?? user.uid).foregroundStyle(.secondary)
                    Button("Sign out") { Task { await model.signOut() } }
                } else {
                    Button(model.isSigningIn ? "Signing in…" : "Sign in with Google") {
                        Task { await model.signIn() }
                    }
                    .disabled(model.isSigningIn)
                }
            }
            .padding(12)
            Divider()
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
        }
    }

    @ViewBuilder
    private var libraryTable: some View {
        #if os(macOS)
        Table(model.filteredLibrary) {
            TableColumn("Title") { row in
                Button(row.title) { Task { await model.open(row) } }
                    .buttonStyle(.plain)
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
