import Foundation
import Observation
import IDTAPAPI
import IDTAPCore

/// Transcription files kept on this Mac ("On this Mac" in the library): imported from anywhere
/// (File ▸ Import Transcription…, or dropped on the library), opened and edited offline, saved
/// back to their file with ⌘S, and uploaded to swara.studio as a new transcription when wanted.
///
/// They live in `~/Library/Application Support/studio.swara.idtap/Local Transcriptions/`, one
/// Piece JSON per file. `.uploads.json` beside them records which were uploaded, and as what.
@Observable
@MainActor
final class LocalLibrary {
    struct Item: Identifiable, Equatable {
        var id: String { summary.id }
        let url: URL
        var summary: TranscriptionSummary
        /// The swara.studio transcription this file became, if it was uploaded.
        var uploadedID: String?
        var uploadedDate: Date?
    }

    private(set) var items: [Item] = []
    /// Counts reloads, so the Recordings library re-reads the Recordings folder after any change
    /// (a recording can change while the transcription list stays the same).
    private(set) var reloads = 0

    /// The folder the local transcriptions live in (created on first use).
    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // IDTAP_LOCAL_LIBRARY_DIR points scripted checks at a scratch folder.
        let dir = ProcessInfo.processInfo.environment["IDTAP_LOCAL_LIBRARY_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? base.appendingPathComponent("studio.swara.idtap/Local Transcriptions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private nonisolated static var indexURL: URL { folder.appendingPathComponent(".uploads.json") }

    /// A local item's id: "local:" + its file name.
    nonisolated static func id(for url: URL) -> String { "local:" + url.lastPathComponent }

    /// The file behind a local id, if it is one of this library's (and still exists).
    nonisolated static func url(forID id: String) -> URL? {
        guard id.hasPrefix("local:") else { return nil }
        let name = String(id.dropFirst("local:".count))
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    init() {
        reload()
        watchFolder()
    }

    /// Every window's library reads `items`, so they all follow the folder: a save (written
    /// atomically, which renames into the folder), an import, a trash, or a change made in the
    /// Finder reloads the list, coalesced over a short delay.
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var reloadPending = false

    private func watchFolder() {
        let fd = open(Self.folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.reloadPending else { return }
                self.reloadPending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.reloadPending = false
                        self?.reload()
                    }
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: Listing

    /// Each transcription file's summary, parsed once per version of the file (modification date
    /// and size). The library list, the Singer menu and the voice's recordings all read the
    /// folder, often (the control box on every render, the folder watcher after every save);
    /// with this only a file that changed is read and parsed again.
    private nonisolated static let summaries = SummaryCache()

    final class SummaryCache: @unchecked Sendable {
        private struct Entry { var date: Date?; var size: Int?; var summary: TranscriptionSummary? }
        private var entries: [String: Entry] = [:]
        private let lock = NSLock()

        /// (file, summary) of every transcription file in `folder`, dated by modification.
        func all(in folder: URL) -> [(URL, TranscriptionSummary)] {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles])) ?? [])
                .filter { $0.pathExtension.lowercased() == "json" }
            lock.lock(); defer { lock.unlock() }
            var seen = Set<String>()
            let out: [(URL, TranscriptionSummary)] = files.compactMap { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                let date = v?.contentModificationDate, size = v?.fileSize
                seen.insert(url.path)
                if let e = entries[url.path], e.date == date, e.size == size {
                    return e.summary.map { (url, $0) }
                }
                var s = (try? Data(contentsOf: url)).flatMap { LocalLibrary.summary(from: $0, url: url) }
                s?.dateModified = date
                entries[url.path] = Entry(date: date, size: size, summary: s)
                return s.map { (url, $0) }
            }
            entries = entries.filter { seen.contains($0.key) }
            return out
        }
    }

    func reload() {
        reloads += 1
        let index = Self.readIndex()
        let recs = Self.readRecordingsIndex(), places = Self.readLocations()
        items = Self.summaries.all(in: Self.folder).map { url, s in
            let up = index[url.lastPathComponent]
            var s = s
            // The location rule (#18): the file's own, else its recording's label from this Mac.
            let l = Self.location(file: s.location, recordingLabel: recs[url.lastPathComponent].flatMap { places[$0] })
            s.location = l.isEmpty ? nil : l
            return Item(url: url, summary: s, uploadedID: up?.id, uploadedDate: up?.date)
        }
    }

    /// The library row for a transcription file: title, raga, instrumentation and length from
    /// the JSON; editable, since it is the user's own copy. Nil if it is not a transcription.
    nonisolated static func summary(from data: Data, url: URL) -> TranscriptionSummary? {
        guard let obj = Self.pieceObject(from: data) else { return nil }
        let raga = (obj["raga"] as? [String: Any])?["name"] as? String
        let inst = (obj["instrumentation"] as? [Any])?.compactMap { $0 as? String } ?? []
        // An empty or default title says nothing; the file name does.
        let stored = (obj["title"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let title = (stored.isEmpty || stored.lowercased() == "untitled") ? url.deletingPathExtension().lastPathComponent : stored
        let soloist = (obj["soloist"] as? String)?.trimmingCharacters(in: .whitespaces)
        return TranscriptionSummary(id: id(for: url), title: title, audioID: obj["audioID"] as? String,
                                    instrumentation: inst, ragaName: raga, userID: nil, dateModified: nil,
                                    canEdit: true, durTot: obj["durTot"] as? Double,
                                    soloist: soloist?.isEmpty == false ? soloist : nil,
                                    location: obj["location"] as? String)   // as stored; reload applies the rule
    }

    /// The Piece JSON object in a file: a transcription document, or one wrapped in
    /// `pieceJson` (contract fixtures). Nil for anything that is not a transcription.
    nonisolated static func pieceObject(from data: Data) -> [String: Any]? {
        guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let inner = obj["pieceJson"] as? [String: Any] { obj = inner }
        guard obj["phraseGrid"] is [Any] || obj["phrases"] is [Any] else { return nil }
        return obj
    }

    // MARK: Import

    /// Copy transcription files into the local library. Returns the new items and, for each
    /// file that was not imported, why.
    @discardableResult
    func importFiles(_ urls: [URL]) -> (imported: [Item], errors: [String]) {
        var made: [URL] = []
        var errors: [String] = []
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: src) else { errors.append("\(src.lastPathComponent): could not be read"); continue }
            guard let obj = Self.pieceObject(from: data) else {
                errors.append("\(src.lastPathComponent): not an IDTAP transcription (no phrases)")
                continue
            }
            // It must also load as a piece with something in it.
            guard let json = try? JSONSerialization.data(withJSONObject: obj),
                  let value = try? JSONValue.parse(json),
                  !Piece.fromJSON(value).phraseGrid.allSatisfy({ $0.isEmpty }) else {
                errors.append("\(src.lastPathComponent): the transcription has no phrases")
                continue
            }
            let dest = Self.freeName(for: src.deletingPathExtension().lastPathComponent)
            do { try json.write(to: dest, options: .atomic); made.append(dest) }
            catch { errors.append("\(src.lastPathComponent): \(error.localizedDescription)") }
        }
        reload()
        return (items.filter { made.contains($0.url) }, errors)
    }

    /// `name.json`, or `name 2.json`, `name 3.json`… so an import never overwrites a file. In the
    /// transcription folder a name is also skipped while anything is still kept under it (a
    /// recording, a model run, a draft — left by a file trashed in the Finder, or before trashing
    /// cleaned these up), so a new file never inherits them.
    private nonisolated static func freeName(for base: String, in dir: URL? = nil, ext: String = "json") -> URL {
        let dir = dir ?? folder
        let clean = base.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let stem = clean.isEmpty ? "Transcription" : clean
        var url = dir.appendingPathComponent(stem + "." + ext)
        var n = 2
        let checkLeftovers = dir.standardizedFileURL == folder.standardizedFileURL
        while FileManager.default.fileExists(atPath: url.path) || (checkLeftovers && hasLeftovers(url.lastPathComponent)) {
            url = dir.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: New transcriptions

    /// Make a new, empty transcription file (one silent phrase of `duration` seconds) and return
    /// it. With `recording`, that audio file is copied in as its recording, and the transcription
    /// is as long as the recording.
    func createTranscription(title: String, ragaName: String, fundamental: Double, instrument: Instrument,
                             duration: Double, recording: URL? = nil, audioID: String? = nil,
                             tradition: Tradition = .hindustani) throws -> Item {
        let length = recording.flatMap { MediaLoaders.recordingDuration(of: $0) } ?? duration
        var piece = Piece.newTranscription(title: title, ragaName: ragaName, fundamental: fundamental,
                                           instrument: instrument, duration: length)
        // A recording on swara.studio: the transcription names it, and opens with the server's
        // recording, spectrogram and melograph.
        piece.audioID = audioID
        // Hindustani leaves `system` absent; another tradition names its phoneme pack (PROP-7).
        // The upload body is this file, so the system goes up with it.
        piece.system = tradition.systemForNewPiece
        let url = Self.freeName(for: title)
        try piece.toJSON().serializedData().write(to: url, options: .atomic)
        if let recording { try attachRecording(recording, to: url) }
        reload()
        guard let item = items.first(where: { $0.url == url }) else { throw CocoaError(.fileWriteUnknown) }
        return item
    }

    /// A copy of `piece` as a new transcription on this Mac, with no swara.studio id (Edit
    /// Tradition's "Keep a Copy, Then Switch"). The recording isn't copied.
    @discardableResult
    nonisolated static func saveCopy(of piece: Piece, title: String) throws -> URL {
        var copy = piece
        copy.id = nil
        copy.title = title
        let url = freeName(for: title)
        try copy.toJSON().serializedData().write(to: url, options: .atomic)
        return url
    }

    /// Sets a transcription file's tradition, clearing phonemes the tradition can't use (a
    /// model transcription made for another tradition: the model writes Hindi vowels).
    nonisolated static func setTradition(_ tradition: Tradition, file: URL) throws {
        var piece = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: file)))
        try piece.setTradition(tradition, clearingPhonemes: true)
        try piece.toJSON().serializedData().write(to: file, options: .atomic)
    }

    // MARK: Recordings

    /// Where the recordings of local transcriptions are kept (a folder beside them; the
    /// listing shows only the .json files).
    nonisolated static var recordingsFolder: URL {
        let dir = folder.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private nonisolated static var recordingsIndexURL: URL { folder.appendingPathComponent(".recordings.json") }

    private nonisolated static func readRecordingsIndex() -> [String: String] {
        (try? Data(contentsOf: recordingsIndexURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// Something is still kept under this file name though the file is gone.
    private nonisolated static func hasLeftovers(_ name: String) -> Bool {
        readRecordingsIndex()[name] != nil
            || ModelOutputStore.runID(for: folder.appendingPathComponent(name)) != nil
            || DocumentSession.draftExists(forID: "local:" + name)
    }

    /// The recording attached to a local transcription file, if it has one (and it is still there).
    nonisolated static func recordingURL(for file: URL) -> URL? {
        guard let data = try? Data(contentsOf: recordingsIndexURL),
              let index = try? JSONDecoder().decode([String: String].self, from: data),
              let name = index[file.lastPathComponent] else { return nil }
        let url = recordingsFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Recording files (the Recordings library, #21)

    /// One audio file in the Recordings folder, with the transcriptions on this Mac that use it.
    struct RecordingFile: Identifiable, Equatable, Sendable {
        var id: String { url.lastPathComponent }
        let url: URL
        /// The transcription files (names) this recording is attached to; empty for one no
        /// transcription uses (left by a file deleted in the Finder, or before trashing cleaned up).
        let transcriptionFiles: [String]
        let bytes: Int
        let seconds: Double?
        let hasVoicePreset: Bool
        /// The label this Mac kept for the recording (room, mic, source), if any.
        let locationLabel: String?
        var isUnused: Bool { transcriptionFiles.isEmpty }
    }

    /// Every audio file in the Recordings folder (not the hidden indexes, not voice presets).
    nonisolated static func recordingAudioFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: recordingsFolder, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])) ?? [])
            .filter { !$0.lastPathComponent.hasSuffix(".voice.json") && !$0.hasDirectoryPath }
    }

    /// Every recording on this Mac, used or not. Reads each file's length, so call it off the
    /// main thread for a big folder.
    nonisolated static func recordingFiles() -> [RecordingFile] {
        var users: [String: [String]] = [:]
        for (file, rec) in readRecordingsIndex() { users[rec, default: []].append(file) }
        let places = readLocations()
        let fm = FileManager.default
        return recordingAudioFiles().map { url in
            let name = url.lastPathComponent
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return RecordingFile(url: url,
                                 transcriptionFiles: (users[name] ?? []).filter { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }.sorted(),
                                 bytes: bytes, seconds: MediaLoaders.recordingDuration(of: url),
                                 hasVoicePreset: fm.fileExists(atPath: voicePresetURL(for: url).path),
                                 locationLabel: places[name])
        }
    }

    enum RecordingTrashError: Error, LocalizedError {
        case inUse([String])
        var errorDescription: String? {
            switch self {
            case .inUse(let files):
                return "It is the recording of \(files.joined(separator: ", ")). Move that transcription to the Trash instead; its recording goes with it."
            }
        }
    }

    /// Move a recording that no transcription uses to the Trash, with its voice preset and
    /// location label. A recording a transcription uses is refused: it goes with that
    /// transcription (`moveToTrash`), so a transcription never loses its audio.
    func trashUnusedRecording(_ url: URL) throws {
        let name = url.lastPathComponent
        let index = Self.readRecordingsIndex()
        let fm = FileManager.default
        let users = index.filter { $0.value == name && fm.fileExists(atPath: Self.folder.appendingPathComponent($0.key).path) }.map(\.key)
        guard users.isEmpty else { throw RecordingTrashError.inUse(users.sorted()) }
        try fm.trashItem(at: url, resultingItemURL: nil)
        let preset = Self.voicePresetURL(for: url)
        if fm.fileExists(atPath: preset.path) { try? fm.trashItem(at: preset, resultingItemURL: nil) }
        var locations = Self.readLocations()
        if locations.removeValue(forKey: name) != nil, let data = try? JSONEncoder().encode(locations) {
            try? data.write(to: Self.locationsIndexURL, options: .atomic)
        }
        // Index entries of transcription files that are gone stop pointing at it.
        let stale = index.filter { $0.value == name }
        if !stale.isEmpty, let data = try? JSONEncoder().encode(index.filter { $0.value != name }) {
            try? data.write(to: Self.recordingsIndexURL, options: .atomic)
        }
        reload()
    }

    // MARK: Singers

    /// A singer's pooled voice (atsl preset JSON from all their recordings on this Mac):
    /// "Voices/<singer>.voice.json" beside the transcriptions.
    nonisolated static func singerVoiceURL(_ singer: String) -> URL {
        let dir = folder.appendingPathComponent("Voices", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let clean = singer.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        return dir.appendingPathComponent((clean.isEmpty ? "Singer" : clean) + ".voice.json")
    }

    /// (file, singer) of every transcription file on this Mac that names a singer, as saved on
    /// disk (through the summary cache: only changed files are read again).
    nonisolated private static func singerLabels() -> [(URL, String)] {
        summaries.all(in: folder).compactMap { url, s in s.soloist.map { (url, $0) } }
    }

    /// The singers named on transcriptions on this Mac, for the Singer menu.
    nonisolated static func singers() -> [String] {
        Array(Set(singerLabels().map(\.1))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The recordings of every transcription on this Mac labelled `singer` (case and surrounding
    /// spaces ignored), as saved on disk.
    nonisolated static func recordings(ofSinger singer: String) -> [URL] {
        let key = singer.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return [] }
        let index = readRecordingsIndex()                        // once, not once per file
        return singerLabels().filter { $0.1.lowercased() == key }.compactMap { file, _ in
            index[file.lastPathComponent].map { recordingsFolder.appendingPathComponent($0) }
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }

    // MARK: Locations (the recording chain: room, mic, source)

    private nonisolated static var locationsIndexURL: URL { recordingsFolder.appendingPathComponent(".locations.json") }

    private nonisolated static func readLocations() -> [String: String] {
        (try? Data(contentsOf: locationsIndexURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// Transcription Info on a file in the library (#18), without opening it: title, singer and
    /// location written into the file at once (dateModified too), as ⌘S would.
    nonisolated static func setInfo(of url: URL, title: String, singer: String, location: String) throws {
        var p = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: url)))
        let t = title.trimmingCharacters(in: .whitespaces), s = singer.trimmingCharacters(in: .whitespaces)
        let l = location.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { p.title = t }
        p.soloist = s.isEmpty ? nil : s
        // Untouched, the field keeps what it had (the web's default stays the default).
        if l != Self.location(file: p.location, recordingLabel: nil) { p.location = l }
        p.dateModified = Date()
        try p.toJSON().serializedData().write(to: url, options: .atomic)
    }

    /// A transcription's `location` field when it says something (#18): not empty, and not the
    /// web's default "Santa Cruz", which every transcription made there carries unasked.
    nonisolated static func meaningfulLocation(_ s: String?) -> String? {
        let t = s?.trimmingCharacters(in: .whitespaces) ?? ""
        return t.isEmpty || t == webDefaultLocation ? nil : t
    }
    nonisolated static let webDefaultLocation = "Santa Cruz"

    /// A transcription's location (#18): its file's own, even when cleared to nothing; only
    /// the web's untouched default (or none at all) falls back to the label this Mac kept for
    /// the recording before locations were saved in files.
    nonisolated static func location(file: String?, recordingLabel: String?) -> String {
        let t = file?.trimmingCharacters(in: .whitespaces) ?? webDefaultLocation
        return t == webDefaultLocation ? (recordingLabel ?? "") : t
    }

    /// Each recording's location by that rule, for voice pooling and the Location menu.
    nonisolated private static func effectiveLocations() -> [String: String] {
        var out = readLocations()
        let recs = readRecordingsIndex()
        for (url, s) in summaries.all(in: folder) {
            guard let rec = recs[url.lastPathComponent] else { continue }
            let l = location(file: s.location, recordingLabel: out[rec])
            out[rec] = l.isEmpty ? nil : l
        }
        return out
    }

    /// Where a recording on this Mac was made (room, mic, source), as labelled, or nil. This is
    /// the label kept with the recording; a transcription's own `location` comes first (#18).
    nonisolated static func location(ofRecording rec: URL) -> String? {
        readLocations()[rec.lastPathComponent]
    }

    nonisolated static func setLocation(_ name: String?, ofRecording rec: URL) {
        var index = readLocations()
        let clean = name?.trimmingCharacters(in: .whitespaces) ?? ""
        index[rec.lastPathComponent] = clean.isEmpty ? nil : clean
        if let data = try? JSONEncoder().encode(index) { try? data.write(to: locationsIndexURL, options: .atomic) }
    }

    /// The locations named on this Mac, for the Location menu.
    nonisolated static func locations() -> [String] {
        Array(Set(effectiveLocations().values)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Recordings on this Mac at `location` (case ignored); of `singer` too when one is given.
    nonisolated static func recordings(atLocation location: String, singer: String?) -> [URL] {
        let key = location.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return [] }
        let index = effectiveLocations()
        let pool: [URL]
        if let singer, !singer.trimmingCharacters(in: .whitespaces).isEmpty {
            pool = recordings(ofSinger: singer)
        } else {
            pool = ((try? FileManager.default.contentsOfDirectory(at: recordingsFolder, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? [])
                .filter { !$0.lastPathComponent.hasSuffix(".voice.json") }
        }
        return pool.filter { index[$0.lastPathComponent]?.lowercased() == key }
    }

    /// The voice of `singer` (may be empty) at `location`: tilt and tract scale, which follow the
    /// recording chain. "Voices/<singer> @ <location>.voice.json".
    nonisolated static func locationVoiceURL(singer: String, location: String) -> URL {
        let name = (singer.trimmingCharacters(in: .whitespaces) + " @ " + location.trimmingCharacters(in: .whitespaces))
            .trimmingCharacters(in: .whitespaces)
        return singerVoiceURL(name)
    }

    /// Where the voice preset of a recording on this Mac is kept: beside it, as
    /// "<recording file name>.voice.json" (atsl's preset JSON, from VoicePresetMaker).
    nonisolated static func voicePresetURL(for recording: URL) -> URL {
        recording.deletingLastPathComponent().appendingPathComponent(recording.lastPathComponent + ".voice.json")
    }

    enum RecordingError: Error, LocalizedError {
        case alreadyAttached(String)
        var errorDescription: String? {
            switch self {
            case .alreadyAttached(let name):
                return "It already has a recording (\(name)). A transcription's recording can't be replaced; make a new transcription for another recording."
            }
        }
    }

    /// Copy an audio file in as a local transcription's recording and return the copy. A
    /// transcription gets its recording once: its timings were made against that audio, so a
    /// replacement is refused (make a new transcription instead). The one exception is
    /// `replacingUnplayable`: the attached file could not be played (the caller found it so),
    /// and it goes to the Trash once the new copy is in.
    @discardableResult
    nonisolated static func attachRecording(_ audio: URL, toFile file: URL, replacingUnplayable: Bool = false) throws -> URL {
        let scoped = audio.startAccessingSecurityScopedResource()
        defer { if scoped { audio.stopAccessingSecurityScopedResource() } }
        var index = readRecordingsIndex()
        let old = index[file.lastPathComponent].map { recordingsFolder.appendingPathComponent($0) }
        if let old, FileManager.default.fileExists(atPath: old.path), !replacingUnplayable {
            throw RecordingError.alreadyAttached(old.lastPathComponent)
        }
        let dest = freeName(for: file.deletingPathExtension().lastPathComponent, in: recordingsFolder,
                            ext: audio.pathExtension.isEmpty ? "audio" : audio.pathExtension.lowercased())
        try FileManager.default.copyItem(at: audio, to: dest)
        index[file.lastPathComponent] = dest.lastPathComponent
        try JSONEncoder().encode(index).write(to: recordingsIndexURL, options: .atomic)
        if let old, old != dest, FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.trashItem(at: old, resultingItemURL: nil)
        }
        return dest
    }

    func attachRecording(_ audio: URL, to file: URL) throws {
        try Self.attachRecording(audio, toFile: file)
    }

    // MARK: Changes

    /// Move a file to the Trash (recoverable from there), with everything kept under its file
    /// name: its recording (and that recording's voice preset and location label) goes to the
    /// Trash too, and its upload record, model-run link and draft are dropped. A later file
    /// given the same name (`freeName` hands it out again) then starts clean instead of
    /// inheriting the old recording, draft or model run. The caller makes sure the file is not
    /// open in a window.
    func moveToTrash(_ item: Item) throws {
        let name = item.url.lastPathComponent
        try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        var index = Self.readIndex()
        index[name] = nil
        Self.writeIndex(index)
        Self.trashRecording(ofFile: name)
        ModelOutputStore.forget(transcriptionFile: name)
        DocumentSession.discardDraft(forID: Self.id(for: item.url))
        reload()
    }

    private nonisolated static func trashRecording(ofFile name: String) {
        var index = readRecordingsIndex()
        guard let rec = index.removeValue(forKey: name) else { return }
        let url = recordingsFolder.appendingPathComponent(rec)
        let fm = FileManager.default
        for u in [url, voicePresetURL(for: url)] where fm.fileExists(atPath: u.path) {
            try? fm.trashItem(at: u, resultingItemURL: nil)
        }
        var locations = readLocations()
        if locations.removeValue(forKey: rec) != nil, let data = try? JSONEncoder().encode(locations) {
            try? data.write(to: locationsIndexURL, options: .atomic)
        }
        if let data = try? JSONEncoder().encode(index) { try? data.write(to: recordingsIndexURL, options: .atomic) }
    }

    func markUploaded(_ item: Item, as id: String) {
        var index = Self.readIndex()
        index[item.url.lastPathComponent] = .init(id: id, date: Date())
        Self.writeIndex(index)
        reload()
    }

    /// The body for `insertNewTranscription`: the file's transcription as a NEW document —
    /// no `_id` (a copy of a server piece would otherwise clash with the original), fresh
    /// `dateCreated` / `dateModified` (the server runs `new Date()` on both), and private
    /// sharing. The server stamps the owner from the session.
    nonisolated static func uploadBody(from data: Data, now: Date = Date()) -> Data? {
        guard var obj = pieceObject(from: data) else { return nil }
        obj["_id"] = nil
        obj["userID"] = nil
        let stamp = WireDate.string(now)
        obj["dateCreated"] = stamp
        obj["dateModified"] = stamp
        obj["permissions"] = "Private"
        obj["explicitPermissions"] = ["edit": [String](), "view": [String](), "publicView": false] as [String: Any]
        return try? JSONSerialization.data(withJSONObject: obj)
    }

    // MARK: Upload index

    private struct Upload: Codable { var id: String; var date: Date }

    private static func readIndex() -> [String: Upload] {
        guard let data = try? Data(contentsOf: indexURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Upload].self, from: data)) ?? [:]
    }

    private static func writeIndex(_ index: [String: Upload]) {
        if let data = try? JSONEncoder().encode(index) { try? data.write(to: indexURL, options: .atomic) }
    }
}
