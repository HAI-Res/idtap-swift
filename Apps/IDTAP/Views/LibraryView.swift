import SwiftUI
import IDTAPAPI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// The library: transcriptions on swara.studio, and transcription files on this Mac. Every
/// column sorts (click its header); the search box looks through every column, as plain words
/// or as a regular expression.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.openWindow) private var openWindow
    @State private var renameTarget: TranscriptionSummary?
    /// Right-click ▸ Transcription Info… on a file on this Mac that no window has open (#18).
    @State private var infoTarget: LocalLibrary.Item?
    @State private var cloneTarget: TranscriptionSummary?
    @State private var deleteTarget: TranscriptionSummary?
    @State private var uploadTarget: LocalLibrary.Item?
    @State private var trashTarget: LocalLibrary.Item?
    /// A piece the user asked to delete that is open in a window: say so instead.
    @State private var openTarget: TranscriptionSummary?
    @State private var newTitle = ""
    @State private var query = ""
    @AppStorage("studio.swara.idtap.librarySearchRegex") private var regex = false
    @State private var onlineOrder = [KeyPathComparator(\LibraryRow.modified, order: .reverse)]
    @State private var localOrder = [KeyPathComparator(\LibraryRow.modified, order: .reverse)]
    @State private var notice: String?
    /// The highlighted row (one click selects; double-click or Return opens).
    @State private var selection: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            Divider()
            if model.libraryKind == .recordings {
                RecordingLibraryView()
            } else {
            recentStrip
            HStack(spacing: 10) {
                Picker("", selection: $model.librarySource) {
                    Text("swara.studio").tag(LibrarySource.online)
                    Text("On this Mac (\(model.local.items.count))").tag(LibrarySource.local)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                searchField
                if model.librarySource == .online {
                    Button("Refresh") { Task { await model.refreshLibrary() } }
                        .disabled(model.isLoadingLibrary || model.user == nil)
                    if model.libraryFromCache { Text("offline copy").foregroundStyle(.secondary) }
                } else {
                    Button("Import…") { importWithPanel() }
                        .help("Add transcription files (Piece JSON) from your Mac; you can also drop them here (⇧⌘I)")
                    Button { revealFolder() } label: { Image(systemName: "folder") }
                        .help("Show the local transcriptions folder in Finder")
                }
            }
            .padding(12)
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if model.librarySource == .online && model.user == nil {
                signedOut
            } else {
                table
            }
            }
        }
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.libraryKind == .transcriptions else { return false }
            importFiles(urls.filter { $0.pathExtension.lowercased() == "json" })
            return true
        }
        #endif
        .task {
            if model.user == nil { await model.restoreSession() }
            else if model.library.isEmpty { await model.refreshLibrary() }
            await model.loadEditableCollections()
            model.local.reload()
        }
        .sheet(item: $infoTarget) { item in
            TranscriptionInfoSheet(initial: .init(title: item.summary.title, singer: item.summary.soloist ?? "",
                                                  location: item.summary.location ?? ""),
                                   canChange: true) { info in
                do {
                    try LocalLibrary.setInfo(of: item.url, title: info.title, singer: info.singer, location: info.location)
                    model.local.reload()
                } catch { model.lastError = "Transcription Info not saved: \(error.localizedDescription)" }
            }
        }
        .alert("Rename transcription", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Rename") { if let t = renameTarget { Task { await model.rename(t, title: newTitle) } }; renameTarget = nil }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .alert("Clone transcription", isPresented: Binding(get: { cloneTarget != nil }, set: { if !$0 { cloneTarget = nil } })) {
            TextField("Title of the copy", text: $newTitle)
            Button("Clone") {
                if let t = cloneTarget {
                    Task { if let copy = await model.clone(t, title: newTitle) { await window.open(copy) } }
                }
                cloneTarget = nil
            }
            Button("Cancel", role: .cancel) { cloneTarget = nil }
        } message: { Text("The copy is private and owned by you.") }
        .alert("Delete transcription?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("Delete", role: .destructive) {
                if let t = deleteTarget { if selection == t.id { selection = nil }; Task { await model.delete(t) } }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: { Text(deleteTarget.map { "“\($0.title)” will be removed from the server. This cannot be undone." } ?? "") }
        .alert(uploadTarget.map { "Upload “\($0.summary.title)” to swara.studio?" } ?? "",
               isPresented: Binding(get: { uploadTarget != nil }, set: { if !$0 { uploadTarget = nil } })) {
            Button("Upload") {
                // Read the target now: dismissing the alert clears it before the task runs.
                let item = uploadTarget
                Task { if let item { await upload(item) } }
            }
            Button("Cancel", role: .cancel) { uploadTarget = nil }
        } message: {
            Text(uploadTarget?.uploadedID != nil
                 ? "It was uploaded before; this makes another new transcription. The file on this Mac stays as it is."
                 : "It becomes a new private transcription in your swara.studio library. The file on this Mac stays as it is.")
        }
        .alert("Move “\(trashTarget?.summary.title ?? "")” to the Trash?",
               isPresented: Binding(get: { trashTarget != nil }, set: { if !$0 { trashTarget = nil } })) {
            Button("Move to Trash", role: .destructive) {
                let item = trashTarget
                if let item {
                    if selection == item.id { selection = nil }
                    model.trashLocal(item)
                }
            }
            Button("Cancel", role: .cancel) { trashTarget = nil }
        } message: { Text("You can get it back from the Trash, with its recording. Anything uploaded to swara.studio is not affected.") }
        .alert("“\(openTarget?.title ?? "")” is open in a window",
               isPresented: Binding(get: { openTarget != nil }, set: { if !$0 { openTarget = nil } })) {
            Button("Show Window") {
                if let s = openTarget { model.window(showing: s.id)?.bringToFront() }
                openTarget = nil
            }
            Button("OK", role: .cancel) { openTarget = nil }
        } message: {
            Text("Close it first, or delete it from that window with File ▸ Move to Trash… (or Delete… for a piece on swara.studio).")
        }
        .onChange(of: model.librarySource) { selection = nil }
        .onChange(of: model.libraryKind) { selection = nil }
        .sheet(isPresented: Binding(get: { window.showNewTranscription }, set: { window.showNewTranscription = $0 })) {
            NewTranscriptionSheet()
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 12) {
            Text("IDTAP").font(.title2.weight(.semibold))
            Picker("", selection: Binding(get: { model.libraryKind }, set: { model.libraryKind = $0 })) {
                Text("Transcriptions").tag(LibraryKind.transcriptions)
                Text("Recordings").tag(LibraryKind.recordings)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Transcriptions (⇧⌘L) or the recordings they are made from (⇧⌘R)")
            Button { window.showNewTranscription = true } label: { Label("New Transcription…", systemImage: "plus") }
                .help("Start a new, empty transcription on this Mac, with a recording from this Mac if you have one (⌥⌘N)")
            Spacer()
            if let user = model.user {
                Text(user.name ?? user.email ?? user.uid).foregroundStyle(.secondary)
                Button("Sign out") { Task { await window.requestSignOut() } }
            } else {
                if model.isSigningIn {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser").foregroundStyle(.secondary)
                    Button("Cancel") { model.cancelSignIn() }
                        .keyboardShortcut(.cancelAction)
                        .help("Stop waiting for the browser; you can sign in again right away")
                } else {
                    Button("Sign in with Google") { Task { await model.signIn() } }
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder private var recentStrip: some View {
        if !model.recent.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Label("Recent", systemImage: "clock").foregroundStyle(.secondary)
                    ForEach(model.recent.prefix(6)) { s in
                        Button { open(s) } label: {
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
    }

    private var searchField: some View {
        let result = filtered
        return HStack(spacing: 6) {
            TextField(regex ? "Regular expression, any column (e.g. ^SIP|yaman)" : "Search every column",
                      text: $query)
                .textFieldStyle(.roundedBorder)
            Toggle(isOn: $regex) { Text(".*").font(.system(.body, design: .monospaced)) }
                .toggleStyle(.button)
                .help(regex ? "Regular expression search is on: matches any one column, ignoring case"
                            : "Search with a regular expression")
            if let error = result.error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if !query.isEmpty {
                Text("\(result.rows.count) of \(allRows.count)").font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var signedOut: some View {
        VStack(spacing: 16) {
            ContentUnavailableView("Sign in to see your swara.studio transcriptions",
                                   systemImage: "person.crop.circle",
                                   description: Text("Your browser opens for Google sign-in. Transcription files on this Mac work without signing in: see “On this Mac”."))
            Button("Open demo piece (synthetic sitar, no recording)") { open(DemoPiece.summary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Rows

    private var allRows: [LibraryRow] {
        model.librarySource == .online
            ? model.library.map { LibraryRow($0) }
            : model.local.items.map { LibraryRow($0.summary, local: $0) }
    }

    /// Sorted by the clicked column; rows that tie keep a fixed order (by title, then id), so a
    /// redraw never swaps them under the pointer.
    private func sorted(_ rows: [LibraryRow], _ order: [KeyPathComparator<LibraryRow>]) -> [LibraryRow] {
        rows.sorted(using: order + [KeyPathComparator(\LibraryRow.title), KeyPathComparator(\LibraryRow.id)])
    }

    private var filtered: LibrarySearch.Result {
        LibrarySearch.filter(allRows, query: query, regex: regex)
    }

    @ViewBuilder private var table: some View {
        #if os(macOS)
        if model.librarySource == .online {
            Table(sorted(filtered.rows, onlineOrder), selection: $selection, sortOrder: $onlineOrder) {
                TableColumn("Title", value: \LibraryRow.title) { row in titleCell(row) }
                    .width(min: 160, ideal: 260)
                TableColumn("Raga", value: \LibraryRow.raga) { Text($0.raga) }
                TableColumn("Instrumentation", value: \LibraryRow.instruments) { Text($0.instruments) }
                TableColumn("Singer", value: \LibraryRow.artist) { Text($0.artist) }
                TableColumn("Location", value: \LibraryRow.location) { Text($0.location) }
                TableColumn("Owner", value: \LibraryRow.owner) { Text($0.owner) }
                TableColumn("Length", value: \LibraryRow.length) { Text(clock($0.length)).monospacedDigit() }
                    .width(min: 50, ideal: 60)
                TableColumn("Created", value: \LibraryRow.created) { Text(day($0.summary.dateCreated)) }
                TableColumn("Modified", value: \LibraryRow.modified) { Text(dayTime($0.summary.dateModified)) }
                TableColumn("Edit", value: \LibraryRow.editable) { Text($0.summary.canEdit ? "✓" : "") }
                    .width(min: 34, ideal: 40)
            }
            .modifier(RowActions(rows: filtered.rows, selection: $selection, open: open, menu: rowMenu, delete: requestDelete))
        } else if model.local.items.isEmpty {
            ContentUnavailableView {
                Label("No transcription files yet", systemImage: "doc.badge.plus")
            } description: {
                Text("Import transcription files (Piece JSON) from your Mac, or drop them here. They open and save offline, and can be uploaded to swara.studio.")
            } actions: {
                Button("Import…") { importWithPanel() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(sorted(filtered.rows, localOrder), selection: $selection, sortOrder: $localOrder) {
                TableColumn("Title", value: \LibraryRow.title) { row in titleCell(row) }
                    .width(min: 160, ideal: 300)
                TableColumn("Raga", value: \LibraryRow.raga) { Text($0.raga) }
                TableColumn("Singer", value: \LibraryRow.artist) { Text($0.artist) }
                TableColumn("Location", value: \LibraryRow.location) { Text($0.location) }
                TableColumn("Instrumentation", value: \LibraryRow.instruments) { Text($0.instruments) }
                TableColumn("Length", value: \LibraryRow.length) { Text(clock($0.length)).monospacedDigit() }
                    .width(min: 50, ideal: 60)
                TableColumn("Modified", value: \LibraryRow.modified) { Text(dayTime($0.summary.dateModified)) }
                TableColumn("On swara.studio", value: \LibraryRow.uploaded) { row in
                    Text(row.localItem?.uploadedDate.map { "Uploaded " + day($0) } ?? "—")
                        .foregroundStyle(row.localItem?.uploadedID == nil ? .secondary : .primary)
                }
            }
            .modifier(RowActions(rows: filtered.rows, selection: $selection, open: open, menu: rowMenu, delete: requestDelete))
        }
        #else
        List(filtered.rows) { row in
            Button { open(row.summary) } label: {
                VStack(alignment: .leading) {
                    Text(row.title)
                    Text([row.raga, row.instruments].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        #endif
    }

    private func titleCell(_ row: LibraryRow) -> some View {
        Text(row.title)
            .help("Double-click to open (⌘-double-click: a new window). Right-click for more, including Delete.")
    }

    /// The right-click menu for a row (the row is highlighted while the menu is up).
    @ViewBuilder
    private func rowMenu(_ row: LibraryRow) -> some View {
        if let item = row.localItem { localMenu(item) } else { onlineMenu(row.summary) }
    }

    /// Delete (or, for a file on this Mac, move to the Trash) after asking. Online pieces only
    /// their owner can delete.
    private func requestDelete(_ row: LibraryRow) {
        if let item = row.localItem { askToTrash(item) }
        else if model.isOwner(row.summary) { askToDelete(row.summary) }
        else {
            #if os(macOS)
            NSSound.beep()
            #endif
        }
    }

    @ViewBuilder
    private func onlineMenu(_ row: TranscriptionSummary) -> some View {
        Button("Open") { Task { await window.open(row) } }
        Button("Open in New Window") { openInNewWindow(row) }
        Button("Transcription Info…") { showInfo(row) }
        Button("Clone…") { newTitle = row.title + " (copy)"; cloneTarget = row }
        if row.canEdit {
            Button("Rename…") { newTitle = row.title; renameTarget = row }
        }
        if model.isOwner(row) {
            Divider()
            Button("Make Publicly Viewable") { Task { await model.setPublicView(row, true) } }
            Button("Make Private") { Task { await model.setPublicView(row, false) } }
        }
        Divider()
        Button("Delete…", role: .destructive) { askToDelete(row) }
            .disabled(!model.isOwner(row))
            .help(model.isOwner(row) ? "" : "Only the owner can delete it")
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
    private func localMenu(_ item: LocalLibrary.Item) -> some View {
        Button("Open") { Task { await window.open(item.summary) } }
        Button("Open in New Window") { openInNewWindow(item.summary) }
        Button("Transcription Info…") {
            if model.window(showing: item.id) != nil { showInfo(item.summary) } else { infoTarget = item }
        }
        Divider()
        Button(item.uploadedID == nil ? "Upload to swara.studio…" : "Upload Again to swara.studio…") { uploadTarget = item }
            .disabled(model.user == nil)
        if let id = item.uploadedID, let online = model.library.first(where: { $0.id == id }) {
            Button("Open the Uploaded Copy") { Task { await window.open(online) } }
        }
        Divider()
        #if os(macOS)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        #endif
        Button("Move to Trash…", role: .destructive) { askToTrash(item) }
    }

    /// A piece open in a window can't be deleted from the library: its edits could never be
    /// saved. Close it, or delete it from that window.
    private func askToTrash(_ item: LocalLibrary.Item) {
        if model.window(showing: item.id) != nil { openTarget = item.summary } else { trashTarget = item }
    }

    private func askToDelete(_ s: TranscriptionSummary) {
        if model.window(showing: s.id) != nil { openTarget = s } else { deleteTarget = s }
    }

    // MARK: Actions

    /// Open in this window; ⌘-click opens a new window instead.
    private func open(_ s: TranscriptionSummary) {
        #if os(macOS)
        if NSEvent.modifierFlags.contains(.command) { openInNewWindow(s); return }
        #endif
        Task { await window.open(s) }
    }

    /// Transcription Info… in the window that has the piece open, or after opening it here: the
    /// sheet then edits the open copy (one undoable edit, ⌘S saves), so there is never a second.
    private func showInfo(_ s: TranscriptionSummary) {
        if let other = model.window(showing: s.id) {
            other.bringToFront()
            other.document?.showInfo = true
            return
        }
        Task {
            await window.open(s)
            window.document?.showInfo = true
        }
    }

    /// A new window for the piece, or the window already showing it.
    private func openInNewWindow(_ s: TranscriptionSummary) {
        if let other = model.window(showing: s.id) { other.bringToFront(); return }
        model.summariesForNewWindows[s.id] = s
        openWindow(value: WindowContent.piece(id: s.id, token: UUID()))
    }

    private func upload(_ item: LocalLibrary.Item) async {
        notice = "Uploading “\(item.summary.title)”…"
        if let made = await model.upload(item) {
            notice = "Uploaded “\(item.summary.title)” to swara.studio as a new private transcription (“\(made.title)”)."
        } else {
            notice = nil
        }
    }

    private func importWithPanel() {
        #if os(macOS)
        if let urls = LibraryImport.chooseFiles() { importFiles(urls) }
        #endif
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let result = model.local.importFiles(urls)
        model.librarySource = .local
        if !result.errors.isEmpty {
            model.lastError = "Not imported:\n" + result.errors.joined(separator: "\n")
        }
        if !result.imported.isEmpty {
            notice = result.imported.count == 1
                ? "Imported “\(result.imported[0].summary.title)”."
                : "Imported \(result.imported.count) transcriptions."
        }
    }

    private func revealFolder() {
        #if os(macOS)
        NSWorkspace.shared.open(LocalLibrary.folder)
        #endif
    }

    // MARK: Formatting

    private func clock(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func day(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "" }
    private func dayTime(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "" }
}

#if os(macOS)
/// The Import panel, shared by the library and File ▸ Import Transcription….
enum LibraryImport {
    @MainActor static func chooseFiles() -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = "Import Transcriptions"
        panel.message = "Choose transcription files (Piece JSON) to keep on this Mac."
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        return panel.runModal() == .OK ? panel.urls : nil
    }
}
#endif

#if os(macOS)
/// Finder-style rows: right-click anywhere on a row for its menu (Open, Upload, Delete…);
/// double-click or Return opens it; Delete (⌫) deletes the highlighted row, after asking.
private struct RowActions<Menu: View>: ViewModifier {
    let rows: [LibraryRow]
    @Binding var selection: String?
    let open: (TranscriptionSummary) -> Void
    @ViewBuilder let menu: (LibraryRow) -> Menu
    let delete: (LibraryRow) -> Void

    private func row(_ id: String?) -> LibraryRow? { id.flatMap { id in rows.first { $0.id == id } } }

    func body(content: Content) -> some View {
        content
            .contextMenu(forSelectionType: String.self) { ids in
                if let r = row(ids.first) { menu(r) }
            } primaryAction: { ids in
                if let r = row(ids.first) { open(r.summary) }
            }
            .onDeleteCommand { if let r = row(selection) { delete(r) } }
            .onKeyPress(.delete) { if let r = row(selection) { delete(r); return .handled }; return .ignored }
    }
}
#endif
