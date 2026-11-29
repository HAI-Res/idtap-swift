import SwiftUI
import AVFoundation
import IDTAPAPI
#if os(macOS)
import AppKit
#endif

/// The Recordings library (#21), the library window's other half: the recordings on
/// swara.studio this account can open, and the audio files on this Mac (every file in the
/// Recordings folder, including ones no transcription uses). Same layout as the transcription
/// library: a swara.studio | On this Mac switch, a search field, a sortable table.
///
/// v1 is read-only on swara.studio (Play, New Transcription, Show Transcriptions). On this
/// Mac: Play, Show in Finder, New Transcription, Open Transcription, and Move to Trash for a
/// recording no transcription uses. A used recording goes to the Trash with its transcription.
struct RecordingLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var query = ""
    @State private var selection: String?
    @State private var onlineOrder = [KeyPathComparator(\RecordingRow.title)]
    @State private var localOrder = [KeyPathComparator(\RecordingRow.title)]
    @State private var localFiles: [LocalLibrary.RecordingFile] = []
    @State private var player = RecordingAuditioner()
    @State private var transcriptionsOf: RecordingSummary?
    @State private var trashTarget: LocalLibrary.RecordingFile?
    @State private var notice: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $model.librarySource) {
                    Text("swara.studio").tag(LibrarySource.online)
                    Text("On this Mac (\(localFiles.count))").tag(LibrarySource.local)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                TextField(model.librarySource == .online ? "Search title, singer, raga, event" : "Search file, transcription, singer, location",
                          text: $query)
                    .textFieldStyle(.roundedBorder)
                if !query.isEmpty {
                    Text("\(shown.count) of \(allRows.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if model.librarySource == .online {
                    Button("Refresh") { Task { await model.refreshRecordings() } }
                        .disabled(model.isLoadingRecordings || model.user == nil)
                } else {
                    #if os(macOS)
                    Button { NSWorkspace.shared.open(LocalLibrary.recordingsFolder) } label: { Image(systemName: "folder") }
                        .help("Show the Recordings folder in Finder")
                    #endif
                }
            }
            .padding(12)
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            content
            if player.title != nil { playerStrip }
        }
        .task {
            if model.user != nil, model.serverRecordings.isEmpty { await model.refreshRecordings() }
        }
        .onChange(of: model.user?.uid) { Task { await model.refreshRecordings() } }
        // Follows the folder: any reload of the local library (a save, an import, a trash, a
        // change in the Finder) re-reads the Recordings folder, off the main thread.
        .task(id: model.local.reloads) {
            localFiles = await Task.detached { LocalLibrary.recordingFiles() }.value
        }
        .onChange(of: model.librarySource) { selection = nil }
        .onDisappear { player.stop() }
        .sheet(item: $transcriptionsOf) { r in RecordingTranscriptionsSheet(recording: r) }
        .alert("Move “\(trashTarget?.url.lastPathComponent ?? "")” to the Trash?",
               isPresented: Binding(get: { trashTarget != nil }, set: { if !$0 { trashTarget = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let f = trashTarget {
                    if player.playingID == f.id { player.stop() }
                    do { try model.local.trashUnusedRecording(f.url); notice = "Moved “\(f.url.lastPathComponent)” to the Trash." }
                    catch { model.lastError = error.localizedDescription }
                }
                trashTarget = nil
            }
            Button("Cancel", role: .cancel) { trashTarget = nil }
        } message: { Text("No transcription uses it. You can get it back from the Trash.") }
    }

    // MARK: Table

    @ViewBuilder private var content: some View {
        if model.librarySource == .online {
            if model.user == nil {
                ContentUnavailableView("Sign in to see the recordings on swara.studio", systemImage: "person.crop.circle",
                                       description: Text("Recordings on this Mac work without signing in: see “On this Mac”."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.serverRecordings.isEmpty && model.isLoadingRecordings {
                ProgressView("Loading recordings…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.recordingsError, model.serverRecordings.isEmpty {
                Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                onlineTable
            }
        } else if localFiles.isEmpty {
            ContentUnavailableView("No recordings on this Mac yet", systemImage: "waveform",
                                   description: Text("A recording is kept here when a transcription on this Mac is made with an audio file (New Transcription…)."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            localTable
        }
    }

    private var onlineTable: some View {
        Table(shown.sorted(using: onlineOrder + [KeyPathComparator(\RecordingRow.id)]), selection: $selection, sortOrder: $onlineOrder) {
            TableColumn("Title", value: \RecordingRow.title) { Text($0.title).lineLimit(1) }.width(min: 160, ideal: 260)
            TableColumn("Soloist", value: \RecordingRow.singer) { Text($0.singer).lineLimit(1) }
            TableColumn("Instrument", value: \RecordingRow.instrument) { Text($0.instrument).lineLimit(1) }
            TableColumn("Raga", value: \RecordingRow.raga) { Text($0.raga).lineLimit(1) }
            TableColumn("Length", value: \RecordingRow.length) { Text(clock($0.length)).monospacedDigit() }.width(min: 50, ideal: 60)
            TableColumn("Audio Event", value: \RecordingRow.event) { Text($0.event).lineLimit(1) }
            TableColumn("Track", value: \RecordingRow.track) { Text($0.track > 0 ? "\($0.track)" : "").monospacedDigit() }.width(min: 36, ideal: 44)
            TableColumn("Sa", value: \RecordingRow.sa) { row in
                Text(row.sa > 0 ? String(format: "%.1f", row.sa) + (row.saVerified ? "" : " ?") : "").monospacedDigit()
                    .help(row.saVerified ? "Sa in Hz, checked by a person" : "Sa in Hz, estimated (not checked)")
            }.width(min: 50, ideal: 60)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let r = row(ids.first) { onlineMenu(r) }
        } primaryAction: { ids in
            if let r = row(ids.first) { play(r) }
        }
    }

    private var localTable: some View {
        Table(shown.sorted(using: localOrder + [KeyPathComparator(\RecordingRow.id)]), selection: $selection, sortOrder: $localOrder) {
            TableColumn("File", value: \RecordingRow.title) { Text($0.title).lineLimit(1) }.width(min: 160, ideal: 240)
            TableColumn("Transcriptions", value: \RecordingRow.usedBy) { row in
                Text(row.usedBy.isEmpty ? "None (unused)" : row.usedBy).lineLimit(1)
                    .foregroundStyle(row.usedBy.isEmpty ? .secondary : .primary)
            }.width(min: 120, ideal: 220)
            TableColumn("Singer", value: \RecordingRow.singer) { Text($0.singer).lineLimit(1) }
            TableColumn("Location", value: \RecordingRow.location) { Text($0.location).lineLimit(1) }
            TableColumn("Length", value: \RecordingRow.length) { Text(clock($0.length)).monospacedDigit() }.width(min: 50, ideal: 60)
            TableColumn("Size", value: \RecordingRow.bytes) { Text(ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file)).monospacedDigit() }
                .width(min: 56, ideal: 70)
            TableColumn("Voice", value: \RecordingRow.voice) { Text($0.voice > 0 ? "✓" : "") }
                .width(min: 36, ideal: 44)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let r = row(ids.first) { localMenu(r) }
        } primaryAction: { ids in
            if let r = row(ids.first) { play(r) }
        }
        #if os(macOS)
        .onDeleteCommand { if let r = row(selection) { askToTrash(r) } }
        #endif
    }

    // MARK: Menus

    @ViewBuilder private func onlineMenu(_ row: RecordingRow) -> some View {
        Button(player.playingID == row.id ? "Stop" : "Play") { play(row) }
        Divider()
        Button("New Transcription from This Recording…") {
            if let r = row.server { newTranscription(.server(r)) }
        }
        Button("Show Transcriptions…") { transcriptionsOf = row.server }
    }

    @ViewBuilder private func localMenu(_ row: RecordingRow) -> some View {
        Button(player.playingID == row.id ? "Stop" : "Play") { play(row) }
        Divider()
        Button("New Transcription from This Recording…") {
            if let f = row.local { newTranscription(.file(f.url)) }
        }
        let items = transcriptionItems(row)
        if items.count == 1, let item = items.first {
            Button("Open Transcription “\(item.summary.title)”") { Task { await window.open(item.summary) } }
        } else if items.count > 1 {
            Menu("Open Transcription") {
                ForEach(items) { item in Button(item.summary.title) { Task { await window.open(item.summary) } } }
            }
        }
        Divider()
        #if os(macOS)
        Button("Show in Finder") { if let f = row.local { NSWorkspace.shared.activateFileViewerSelecting([f.url]) } }
        #endif
        Button("Move to Trash…", role: .destructive) { askToTrash(row) }
            .disabled(!(row.local?.isUnused ?? false))
            .help(row.local?.isUnused == true ? "" : "A transcription uses it: it goes to the Trash with that transcription")
    }

    // MARK: Actions

    private func play(_ row: RecordingRow) {
        if player.playingID == row.id { player.stop(); return }
        if let f = row.local {
            player.play(id: row.id, title: row.title) { f.url }
        } else if let r = row.server {
            player.play(id: row.id, title: row.title) { [model] in
                try await model.recordingAudio(id: r.id)
            }
        }
    }

    private func newTranscription(_ recording: NewTranscriptionRecording) {
        player.stop()
        window.newTranscriptionRecording = recording
        window.showNewTranscription = true
    }

    private func askToTrash(_ row: RecordingRow) {
        guard let f = row.local else { return }
        if f.isUnused { trashTarget = f }
        else {
            #if os(macOS)
            NSSound.beep()
            #endif
            notice = "“\(f.url.lastPathComponent)” is the recording of \(row.usedBy). Move that transcription to the Trash instead; its recording goes with it."
        }
    }

    private func transcriptionItems(_ row: RecordingRow) -> [LocalLibrary.Item] {
        guard let f = row.local else { return [] }
        return f.transcriptionFiles.compactMap { name in model.local.items.first { $0.url.lastPathComponent == name } }
    }

    // MARK: Rows

    private var allRows: [RecordingRow] {
        if model.librarySource == .online { return model.serverRecordings.map(RecordingRow.init) }
        let byName = Dictionary(model.local.items.map { ($0.url.lastPathComponent, $0.summary) }, uniquingKeysWith: { a, _ in a })
        return localFiles.map { RecordingRow($0, transcriptions: $0.transcriptionFiles.compactMap { byName[$0] }) }
    }

    private var shown: [RecordingRow] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return allRows }
        return allRows.filter { r in words.allSatisfy { r.searchText.contains($0) } }
    }

    private func row(_ id: String?) -> RecordingRow? { id.flatMap { id in allRows.first { $0.id == id } } }

    // MARK: Player strip

    private var playerStrip: some View {
        HStack(spacing: 10) {
            Button { player.stop() } label: { Image(systemName: "stop.fill") }
                .buttonStyle(.borderless)
                .help("Stop")
            if let title = player.title { Text(title).lineLimit(1).truncationMode(.middle) }
            Spacer()
            if player.downloadProgress != nil {
                ProgressView().controlSize(.small)
                Text("Downloading…").foregroundStyle(.secondary)
            } else if let error = player.error {
                Text(error).foregroundStyle(.red).lineLimit(1)
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text("\(clock(player.currentTime, zero: true)) / \(clock(player.duration, zero: true))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func clock(_ seconds: Double, zero: Bool = false) -> String {
        guard seconds > 0 || zero else { return "" }
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// One row of the Recordings library: a recording on swara.studio or a file on this Mac, with
/// a sortable field for each column.
struct RecordingRow: Identifiable {
    let id: String
    var title = "", singer = "", instrument = "", raga = "", event = "", location = "", usedBy = ""
    var length = 0.0, sa = 0.0
    /// `voice`: 1 when a voice preset was made from it (an Int so the column sorts).
    var track = 0, bytes = 0, voice = 0
    var saVerified = false
    var server: RecordingSummary?
    var local: LocalLibrary.RecordingFile?
    var searchText = ""

    init(_ r: RecordingSummary) {
        id = r.id
        title = r.title.trimmingCharacters(in: .whitespaces)
        singer = ServerRecordingPicker.singer(r)
        instrument = r.soloInstrument ?? ""
        raga = r.raagNames.joined(separator: ", ")
        event = r.parentTitle ?? ""
        track = r.parentTrackNumber.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        length = r.duration ?? 0
        sa = r.saEstimate ?? 0
        saVerified = r.saVerified
        server = r
        searchText = ([title, singer, instrument, raga, event] + r.musicians.map(\.name)).joined(separator: " ").lowercased()
    }

    init(_ f: LocalLibrary.RecordingFile, transcriptions: [TranscriptionSummary]) {
        id = "file:" + f.id
        title = f.url.lastPathComponent
        usedBy = transcriptions.map(\.title).joined(separator: ", ")
        singer = Array(Set(transcriptions.compactMap(\.soloist))).sorted().joined(separator: ", ")
        location = Array(Set(transcriptions.compactMap { LocalLibrary.meaningfulLocation($0.location) })).sorted().first ?? (f.locationLabel ?? "")
        length = f.seconds ?? 0
        bytes = f.bytes
        voice = f.hasVoicePreset ? 1 : 0
        local = f
        searchText = [title, usedBy, singer, location].joined(separator: " ").lowercased()
    }
}

/// Show Transcriptions… on a swara.studio recording: the transcriptions made from it that
/// this account can see. Double-click (or Open) opens one in this window.
struct RecordingTranscriptionsSheet: View {
    let recording: RecordingSummary
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [TranscriptionSummary] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transcriptions of “\(recording.title.trimmingCharacters(in: .whitespaces))”").font(.title3.weight(.semibold))
            Group {
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if rows.isEmpty {
                    Text("No transcriptions of this recording that you can see.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(rows, selection: $selection) {
                        TableColumn("Title") { Text($0.title).lineLimit(1) }
                        TableColumn("Raga") { Text($0.ragaName ?? "").lineLimit(1) }.width(min: 60, ideal: 100)
                        TableColumn("Modified") { Text($0.dateModified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "") }
                            .width(min: 80, ideal: 100)
                    }
                    .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let s = rows.first(where: { $0.id == id }) { open(s) }
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") { if let s = rows.first(where: { $0.id == selection }) { open(s) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 560, height: 380)
        .task {
            do { rows = try await model.transcriptions(ofRecording: recording.id) }
            catch { self.error = "Could not load them: \(error.localizedDescription)" }
            loading = false
        }
    }

    private func open(_ s: TranscriptionSummary) {
        dismiss()
        Task { await window.open(s) }
    }
}

/// Plays one recording at a time for the Recordings library: a file on this Mac, or a
/// swara.studio recording fetched into the media cache first. AVAudioFile opens everything the
/// server serves, Ogg Opus included (see RecordingStreamer), so it plays through an engine.
@Observable
@MainActor
final class RecordingAuditioner {
    private(set) var playingID: String?
    private(set) var title: String?
    private(set) var downloadProgress: Double?
    private(set) var error: String?
    private(set) var duration = 0.0

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    @ObservationIgnored private var sampleRate = 44_100.0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// Seconds played so far.
    var currentTime: Double {
        guard let node, let t = node.lastRenderTime, let pt = node.playerTime(forNodeTime: t) else { return 0 }
        return min(duration, Double(pt.sampleTime) / sampleRate)
    }

    func play(id: String, title: String, audio: @escaping () async throws -> URL) {
        stop()
        generation += 1
        let gen = generation
        playingID = id
        self.title = title
        downloadProgress = 0
        task = Task { [weak self] in
            do {
                let url = try await audio()
                guard let self, self.generation == gen else { return }
                self.downloadProgress = nil
                try self.start(url, generation: gen)
            } catch {
                guard let self, self.generation == gen, !(error is CancellationError) else { return }
                self.downloadProgress = nil
                self.error = "Could not play it: \(error.localizedDescription)"
            }
        }
    }

    private func start(_ url: URL, generation gen: Int) throws {
        let file = try AVAudioFile(forReading: url)
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
        try engine.start()
        sampleRate = file.processingFormat.sampleRate
        duration = Double(file.length) / sampleRate
        node.scheduleFile(file, at: nil) { [weak self] in
            Task { @MainActor in if self?.generation == gen { self?.stop() } }
        }
        node.play()
        self.engine = engine
        self.node = node
    }

    func stop() {
        generation += 1
        task?.cancel(); task = nil
        node?.stop()
        engine?.stop()
        node = nil; engine = nil
        playingID = nil; title = nil; downloadProgress = nil; error = nil; duration = 0
    }
}
