import Foundation
import Observation
import IDTAPAPI
import IDTAPAudio
import IDTAPCanvas
import IDTAPCore
import IDTAPScore

/// One open transcription: its piece, media, engine, viewport and transport state.
/// The playhead is driven by a coarse timer that reads the engine's atomic musical time —
/// never by a display link — so on-screen updates happen at a rate the user chose.
@Observable
@MainActor
final class DocumentSession {
    let summary: TranscriptionSummary
    private let client: IDTAPClientProtocol
    private let pieces: PieceProvider

    // Loading
    var status = "Loading…"
    var loadError: String?
    var mediaProgress: Double = 0
    var isReady = false

    // Content
    var piece: LoadedPiece? { didSet { refreshBarInfo() } }

    /// What the editor bar shows from the piece, kept apart from it so that a dot drag, which
    /// replaces the piece up to 40 times a second, does not re-render the bar (issue #9).
    /// Assigned only when it really changes.
    struct BarTrack: Equatable, Identifiable { var id: Int; var name: String; var hasSecondString: Bool }
    private(set) var barTracks: [BarTrack] = []
    /// Each track's drawable trajectory shapes (ids), by track index.
    private(set) var barShapes: [[Int]] = []
    private func refreshBarInfo() {
        let tracks = piece?.tracks.map { BarTrack(id: $0.id, name: $0.name, hasSecondString: $0.hasSecondString) } ?? []
        if tracks != barTracks { barTracks = tracks }
        let shapes = piece?.model?.instrumentation.map(\.possibleTrajectoryIDs) ?? []
        if shapes != barShapes { barShapes = shapes }
        let editable = piece?.model != nil
        if editable != barEditable { barEditable = editable }
        let info = PieceInfo(duration: piece?.duration, fundamental: piece?.fundamental,
                             ragaName: piece?.model?.raga.name, meterCount: piece?.model?.meters.count ?? 0)
        if info != pieceInfo { pieceInfo = info }
        refreshBarSelection()
    }
    /// The single selected trajectory's shape (id and name), for the bar; nil unless exactly
    /// one is selected.
    struct BarShape: Equatable { var id: Int; var name: String }
    private(set) var barSelectedShape: BarShape?
    private(set) var barEditable = false
    /// The piece's length, Sa, raga and meter count, for the bars and the zoom limits.
    struct PieceInfo: Equatable { var duration: Double?; var fundamental: Double?; var ragaName: String?; var meterCount = 0 }
    private(set) var pieceInfo = PieceInfo()
    private func refreshBarSelection() {
        let shape = selectedTrajectory.map { BarShape(id: $0.id, name: $0.name) }
        if shape != barSelectedShape { barSelectedShape = shape }
    }
    var spectrogram: SpectrogramData?
    var melograph: MelographData?

    // View state (display prefs persist per user in UserDefaults; see DisplayPrefs)
    var viewport = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: 6.5, logFreqMax: 10.5)
    var playheadStyle: PlayheadStyle = .block { didSet { savePrefs() } }
    var playheadTime: Double = 0
    var colormap = "viridis" { didSet { savePrefs() } }
    var intensity: Double = 1 { didSet { savePrefs() } }
    var showSpectrogram = true { didSet { savePrefs() } }    // on at every open (Raymond, 2026-11-09; the web opens without it)
    var showMelograph = true { didSet { savePrefs() } }
    var showSargamLines = true { didSet { savePrefs() } }
    var showLabels = true { didSet { savePrefs() } }
    var showPhonemes = true { didSet { savePrefs() } }
    /// Syllable starts of the syllable tier (a bar across the curve, with the syllable's text when it has any).
    var showSyllables = true { didSet { savePrefs() } }
    /// Where the syllables' text is written: on the curve, in the line along the bottom, or both.
    var syllableTextOnCurve = true { didSet { savePrefs() } }
    var syllableLane = true { didSet { savePrefs() } }
    var showMeter = true { didSet { savePrefs() } }
    var followPlayhead = true { didSet { savePrefs() } }
    /// Time axis labels in recording time (excerpt start added) rather than excerpt time.
    var showRealTime = false
    // Wheel scrolling is an app setting (WheelScrolling.storageKey), read where the timeline is built.
    /// Tracks hidden from the timeline (the web's `track.displaying`).
    var hiddenTracks: Set<Int> = []
    /// Tracks muted in the mix (the web's `track.sounding`).
    var mutedTracks: Set<Int> = [] { didSet { pushMix() } }
    /// Tracks soloed in the mixer: while any channel (a track or the recording) is soloed, only
    /// the soloed ones are heard.
    var soloTracks: Set<Int> = [] { didSet { pushMix() } }
    /// The recording's own channel strip: mute, solo and pan.
    var recordingMuted = false { didSet { pushMix() } }
    var recordingSoloed = false { didSet { pushMix() } }
    var recordingPan: Float = 0 { didSet { engine?.setRecordingPan(recordingPan) } }
    /// Pan per track, -1 (left) … 1 (right).
    var trackPans: [Int: Float] = [:]

    enum EditMode: String, CaseIterable { case select = "Select", draw = "Draw", phraseDivisions = "Phrase divisions", chikaris = "Chikaris", meter = "Meter" }
    /// Hover text for the canvas tooltip plate (fixed corner, never follows the pointer).
    var tooltipText: String?
    /// Pinned legend in the opposite corner: mode, selection, loop.
    var legendText: String? {
        guard piece != nil else { return nil }
        var lines = ["Mode: \(editMode.rawValue)"]
        if editMode == .draw {
            if drawStyle == .curve { lines.append("Curve · drag to draw") }
            else if let n = Self.referenceDotCount(drawShapeID) { lines.append("\(pendingPoints.count) of \(n) dots · \(Trajectory.names[drawShapeID]) · ⌘Z takes a dot back") }
            else { lines.append("\(pendingPoints.count) points · \(Trajectory.names[drawShapeID]) · ⏎ commits") }
        }
        if !selection.isEmpty { lines.append("\(selection.count) selected" + (selectedDot.map { " · dot \($0)" } ?? "")) }
        if let r = loopRegion { lines.append(String(format: "Loop %.2f–%.2f s", r.0, r.1)) }
        if isDirty { lines.append("unsaved changes") }
        return lines.joined(separator: "\n")
    }
    // Control-box checkboxes (EditorComponent.vue's controlBox)
    var playheadReturn = false
    var meterMagnet = false
    var sargamMagnet = true   // EditorComponent opens with sargamMagnetMode on
    /// Drag: Joined (a dot where two trajectories meet moves both) or Detached (only the
    /// dragged trajectory, as the web does). The editor bar's Drag menu.
    var moveJoinedNeighbours = true
    var uniformVowel = false
    var loadedDateModifiedText: String {
        guard let d = loadedDateModified else { return "" }
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return f.string(from: d)
    }

    /// Draw mode: clicked points waiting to become a trajectory (insertTrajectory). Every
    /// change is one step of its own undo (⌘Z takes back the last dot), until it is committed.
    var pendingPoints: [TrajectoryPoint] = [] {
        didSet {
            guard !restoringPending, pendingPoints != oldValue else { return }
            pendingUndo.append(oldValue)
            pendingRedo = []
        }
    }
    @ObservationIgnored private var restoringPending = false
    private(set) var pendingUndo: [[TrajectoryPoint]] = []
    private(set) var pendingRedo: [[TrajectoryPoint]] = []
    /// Drop the pending dots and their undo steps (after a commit, on Esc).
    private func resetPending() {
        restoringPending = true
        pendingPoints = []
        restoringPending = false
        pendingUndo = []
        pendingRedo = []
    }
    private func restorePending(_ pts: [TrajectoryPoint]) {
        restoringPending = true
        pendingPoints = pts
        restoringPending = false
    }

    /// How Draw draws: two reference dots (the trajectory is made as soon as the shape has
    /// its dots) or a freehand curve (drag; made on release).
    enum DrawStyle: String, CaseIterable { case dots = "Dots", curve = "Curve" }
    static let drawStyleKey = "studio.swara.idtap.drawStyle"
    var drawStyle: DrawStyle = DrawStyle(rawValue: UserDefaults.standard.string(forKey: DocumentSession.drawStyleKey) ?? "") ?? .dots {
        didSet {
            UserDefaults.standard.set(drawStyle.rawValue, forKey: Self.drawStyleKey)
            if drawStyle == .curve { resetPending() }
        }
    }
    /// Dots a shape is made from in Dots: start and end (a ladle also its turn); nil for the
    /// shapes made of any number of dots (Simple Multiple, the krintins), which wait for ⏎.
    static func referenceDotCount(_ id: Int) -> Int? {
        switch id {
        case 0, 1, 2, 3, 13: return 2
        case 4, 5: return 3
        default: return nil
        }
    }
    /// Shape id used when committing pending points (Trajectory.names index).
    var drawShapeID: Int = 1
    /// The Pluck / Dampen checkboxes when nothing is selected: what a newly drawn sitar
    /// trajectory gets (the web's internalPluckBool, on by default; dampen off).
    var drawPluck = true
    var drawDampen = false
    var clipboard: TrajectoryClipboard?
    var editMode: EditMode = .select {
        // Into Draw with one trajectory already selected: it stays the one a shape pick
        // changes, so the bar and the shape card keep showing its shape.
        didSet { if editMode == .draw, oldValue != .draw { drawSelectionPicked = selection.count == 1 } }
    }
    /// Track that background clicks and insertions apply to. The other tracks are drawn faded
    /// and can't be clicked (#17 step 5), so switching drops whatever was selected on them.
    var editingTrack = 0 {
        didSet {
            guard editingTrack != oldValue, !selection.isEmpty, let d = piece?.display else { return }
            let mine = Set(d.trajectories.lazy.filter { $0.track == self.editingTrack }.map(\.id))
            let kept = selection.intersection(mine)
            if kept != selection { selection = kept }
        }
    }
    /// The track whose trajectories take clicks and drags, when there's more than one track.
    var activeTrackForCanvas: Int? { (piece?.model?.instrumentation.count ?? 1) > 1 ? editingTrack : nil }
    /// String that drawing and pasting target (0 main, 1 jor/second).
    var editingString = 0
    /// dateModified of the document as loaded, for the save conflict check.
    var loadedDateModified: Date?
    /// The model as loaded (baseline for the conflict summary) and the rules it was grafted with.
    @ObservationIgnored private var loadedModel: Piece?
    @ObservationIgnored private var loadedRules: JSONValue?

    // Editing (M4): selection by trajectory uniqueId, undo/redo by value snapshot of the model.
    var selection: Set<String> = [] {
        didSet {
            if selection.count != 1 { selectedDot = nil }
            if let e = editingTrajectoryID, selection != [e] { editingTrajectoryID = nil }
            refreshBarSelection()
        }
    }
    /// The trajectory being edited (issue #12). A selected trajectory shows its dots; a click
    /// only selects, and the first drag of one of its dots (or its orientation dot) puts it here,
    /// as does pressing a shape (the bar's Shape menu, the shape card, keys 1–8). Cleared when
    /// the selection changes and on Esc.
    var editingTrajectoryID: String?
    /// Put the single selected trajectory in edit, so its dots can be dragged.
    func editSelected() {
        guard selection.count == 1, let id = selection.first, piece?.model?.location(ofTrajectory: id) != nil else { return }
        editingTrajectoryID = id
    }
    /// A shape pressed in the bar's Shape menu or the panel's grid: the shape new trajectories
    /// get, and with one trajectory selected in Select, that trajectory's new shape and edit.
    func pickShape(_ id: Int) {
        drawShapeID = id
        guard shapePickRetypes else { return }
        if barSelectedShape?.id != id { retypeSelected(to: id) }
        if editMode == .select { editSelected() }
    }
    /// Draw: the selection was clicked (not just drawn), so a shape pick retypes it.
    var drawSelectionPicked = false
    /// Whether picking a shape changes the selected trajectory (else it only sets the shape new
    /// trajectories are drawn with): one trajectory selected in Select, or one clicked in Draw
    /// with no dots pending. A trajectory just drawn stays selected but isn't retyped, so
    /// picking the next shape to draw doesn't change it.
    var shapePickRetypes: Bool {
        guard selection.count == 1, barSelectedShape != nil else { return false }
        switch editMode {
        case .select: return true
        case .draw: return drawSelectionPicked && pendingPoints.isEmpty
        default: return false
        }
    }
    /// Index of the selected control point of the single selected trajectory (arrow keys nudge it).
    var selectedDot: Int?
    var isDirty = false
    var lastEditMessage: String?
    /// One step of the edit history: the model from before (undo) or after (redo) the edit
    /// called `label`.
    struct HistoryStep {
        let label: String
        let model: Piece
        let date: Date
    }
    /// The most undo steps kept; the oldest go first. Each step is a snapshot of the model,
    /// which shares storage with its neighbours for the phrases an edit didn't touch, so 200
    /// steps of a long piece stay in the tens of megabytes, not gigabytes.
    static let undoLimit = 200
    /// Edit ▸ Show Edit History (the History sheet).
    var showHistory = false
    /// Edit Transcription ▸ Singer's Voice… (VoiceSheet).
    var showVoice = false
    /// Help ▸ Keys & Mouse (KeysReferenceSheet).
    var showKeysReference = false
    /// A vocal track with a recording on this Mac: the singer's voice can be made.
    var canMakeVoice: Bool {
        localFileURL != nil && recordingFileName != nil &&
            piece?.tracks.contains(where: { $0.instrument == .vocalMale || $0.instrument == .vocalFemale }) == true
    }
    /// The track being edited is a sitar (pluck and dampen apply).
    var editingTrackIsSitar: Bool { piece?.tracks.first(where: { $0.id == editingTrack })?.instrument == .sitar }
    /// Edit Transcription ▸ Transcribe into New Track… (ModelTrackSheet).
    var showModelTrack = false
    /// Add Empty Track… (asks for the new track's title, EditorScreen).
    var showAddTrack = false
    /// Delete Track… (asks first, EditorScreen).
    var showDeleteTrack = false
    /// File ▸ Transcription Info… (TranscriptionInfoSheet, #18).
    var showInfo = false
    /// "Edit Tradition…" (editors only: a piece this user can save).
    var showTradition = false
    /// Set to open the Syllables panel (the editor screen opens it and clears this).
    var showSyllablePanel = false
    var canEditTradition: Bool { canSave && piece?.model != nil }
    private(set) var undoStack: [HistoryStep] = []
    private(set) var redoStack: [HistoryStep] = []
    var canUndo: Bool { !undoStack.isEmpty || !pendingUndo.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty || !pendingRedo.isEmpty }
    /// "Undo Drag dot" / "Redo Delete" for the Edit menu.
    var undoTitle: String { !pendingUndo.isEmpty ? "Undo Dot" : (undoStack.last.map { "Undo \($0.label)" } ?? "Undo") }
    var redoTitle: String { !pendingRedo.isEmpty ? "Redo Dot" : (redoStack.last.map { "Redo \($0.label)" } ?? "Redo") }
    var isEditable: Bool { piece?.model != nil }
    var canSave: Bool {
        guard barEditable else { return false }
        if localFileURL != nil { return true }
        return summary.canEdit && !summary.id.hasPrefix("local:") && !DemoPiece.isDemo(summary.id)
    }

    /// The file behind a piece from the local library ("On this Mac"); ⌘S writes there.
    var localFileURL: URL? { LocalLibrary.url(forID: summary.id) }

    // Transport
    var isPlaying = false
    var speed: Double = 1 { didSet { engine?.speed = speed } }
    var transpositionCents: Double = 0 { didSet { engine?.transpositionCents = transpositionCents } }
    var loopEnabled = false { didSet { pushLoop() } }
    var loopStart: Double = 0 { didSet { pushLoop() } }
    var loopEnd: Double = 0 { didSet { pushLoop() } }
    // The calibration is outside the score and the faders. Edits to individual
    // dynamics and manual mix changes stay relative to this fixed reference.
    private(set) var vocalMatch: VocalLevelMatch?
    private(set) var measuringVoice = false
    private(set) var matchTrack: Int?
    var matchVoiceLevel = true { didSet { pushMix() } }
    @ObservationIgnored private var matchFile: URL?
    @ObservationIgnored private var matchOffset = 0.0
    @ObservationIgnored private var matchLength: Double?
    @ObservationIgnored private var matchTask: Task<Void, Never>?
    // A failed remeasurement also waits for a pause before reverting to manual levels.
    private struct PendingBalance { let match: VocalLevelMatch? }
    private var pendingMatch: PendingBalance?

    private func setMatchFile(_ url: URL, offset: Double = 0, length: Double? = nil) {
        #if os(macOS)
        matchFile = url
        matchOffset = offset
        matchLength = length
        vocalMatch = nil
        measureVoiceLevel()
        #endif
    }

    func measureVoiceLevel() {
        guard !isClosed, let url = matchFile, let tracks = piece?.score.tracks else { return }
        matchTask?.cancel()
        pendingMatch = nil
        measuringVoice = false
        let ids = tracks.indices.filter { tracks[$0].isVocal }
        guard ids.count == 1, let id = ids.first, let part = tracks[id].vocal else {
            matchTrack = nil
            vocalMatch = nil
            pushMix()
            return
        }
        if id != matchTrack { vocalMatch = nil }
        matchTrack = id
        let offset = matchOffset, length = matchLength
        let voice = useRecordingVoice ? recordingVoice : nil
        measuringVoice = true
        pushMix()
        matchTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                VocalLevelMatch.measure(part: part, voice: voice, recording: url, offset: offset, length: length)
            }
            let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                           onCancel: { worker.cancel() })
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            self.measuringVoice = false
            // Never make an unexpected level jump in the middle of playback.
            if self.engine?.isPlaying == true {
                self.pendingMatch = PendingBalance(match: result)
            } else {
                self.vocalMatch = result
                self.pushMix()
            }
        }
    }

    var voiceMatchSummary: String {
        if measuringVoice { return "Measuring…" }
        if pendingMatch != nil { return "Applies on pause" }
        guard let result = vocalMatch else { return "No reliable estimate" }
        return String(format: "Voice %+.1f dB\nRecording %+.1f dB",
                      20 * log10(result.voiceGain), 20 * log10(result.recordingGain))
    }

    var recordingGain: Float = 1 { didSet { pushMix() } }
    var masterGain: Float = 0.8 { didSet { engine?.setMasterGain(masterGain) } }
    var metronomeEnabled = false { didSet { engine?.setMetronome(enabled: metronomeEnabled) } }
    var metronomeGain: Float = 0.6 { didSet { engine?.setMetronomeGain(metronomeGain) } }
    var trackGains: [Int: Float] = [:]
    var secondStringGains: [Int: Float] = [:]
    var chikariGains: [Int: Float] = [:]
    var tuningGains: [Float] = []

    @ObservationIgnored private var engine: AudioEngine?
    @ObservationIgnored private var timer: Timer?

    init(summary: TranscriptionSummary, client: IDTAPClientProtocol, pieces: PieceProvider) {
        self.summary = summary
        self.client = client
        self.pieces = pieces
        loadPrefs()
        startAutosave()
        // One piece plays at a time (as in Logic): another window starting playback pauses this one.
        playObserver = NotificationCenter.default.addObserver(forName: Self.willPlay, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, note.object as AnyObject? !== self, self.engine?.isPlaying == true else { return }
                self.togglePlay()
            }
        }
        notationObserver = NotificationCenter.default.addObserver(forName: PitchNotation.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = PitchNotation.stored
                if self.pitchNotation != now { self.pitchNotation = now }
            }
        }
    }

    /// Posted with the session about to start playing.
    static let willPlay = Notification.Name("studio.swara.idtap.willPlay")
    @ObservationIgnored private var playObserver: NSObjectProtocol?
    @ObservationIgnored private var notationObserver: NSObjectProtocol?

    // MARK: Pitch names and Highlight Trajs

    /// Display ▸ Pitch Names: the scale system and language (shared by every window).
    var pitchNotation: PitchNotation = .stored {
        didSet {
            guard pitchNotation != oldValue else { return }
            if PitchNotation.stored != pitchNotation { PitchNotation.stored = pitchNotation }
            relabelPitches()
        }
    }
    /// View ▸ Syllables in Latin Letters: syllable text transliterated instead of as written (every window).
    var syllablesInLatin: Bool = SyllableScript.stored == .latin {
        didSet {
            guard syllablesInLatin != oldValue else { return }
            SyllableScript.stored = syllablesInLatin ? .latin : .written
            relabelPitches()
        }
    }
    /// Renames the sargam labels and pitch-axis lines without rebuilding the drawing.
    private func relabelPitches() {
        guard var p = piece, let d = p.description else { return }
        p.display = DisplayAdapter.displayPiece(from: d, notation: pitchNotation)
        piece = p
    }

    static let highlightKey = "studio.swara.idtap.highlightTrajs"
    /// Display ▸ Highlight Trajs: while playing, the trajectory under the playhead is drawn
    /// in the playhead's orange (the web's "Highlight Trajs").
    var highlightTrajs: Bool = UserDefaults.standard.object(forKey: DocumentSession.highlightKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(highlightTrajs, forKey: Self.highlightKey) }
    }
    /// Test snapshots: highlight as if playing, without sound.
    @ObservationIgnored var highlightPreview = false
    /// The trajectories under the playhead, while playing with Highlight Trajs on.
    var playingTrajectoryIDs: Set<String> {
        guard highlightTrajs, isPlaying || highlightPreview, let d = piece?.display else { return [] }
        let t = playheadTime
        var out = Set<String>()
        for tr in d.trajectories where !tr.isSilent && !hiddenTracks.contains(tr.track) {
            guard let a = tr.points.first?.t, let b = tr.points.last?.t, a <= t, t < b else { continue }
            out.insert(tr.id)
        }
        return out
    }

    // MARK: Display prefs

    private struct DisplayPrefs: Codable {
        var playhead: String, colormap: String, intensity: Double
        var spectrogram: Bool, melograph: Bool, sargamLines: Bool, labels: Bool, phonemes: Bool, meter: Bool, follow: Bool
        var syllables: Bool?            // absent in prefs saved before 2026-11-20: shown
        var syllableOnCurve: Bool?      // absent before 2026-11-23: both on
        var syllableLane: Bool?
    }
    @ObservationIgnored private var prefsLoaded = false
    private static let prefsKey = "studio.swara.idtap.displayPrefs"

    private func loadPrefs() {
        defer { prefsLoaded = true }
        guard let data = UserDefaults.standard.data(forKey: Self.prefsKey),
              let p = try? JSONDecoder().decode(DisplayPrefs.self, from: data) else { return }
        playheadStyle = p.playhead == "dotted" ? .dotted : (p.playhead == "none" ? .none : .block)
        colormap = p.colormap; intensity = p.intensity
        showMelograph = p.melograph; showSargamLines = p.sargamLines   // (the spectrogram is on at every open)
        showLabels = p.labels; showPhonemes = p.phonemes; showMeter = p.meter; followPlayhead = p.follow
        showSyllables = p.syllables ?? true
        syllableTextOnCurve = p.syllableOnCurve ?? true; syllableLane = p.syllableLane ?? true
    }

    private func savePrefs() {
        guard prefsLoaded else { return }
        let style: String
        switch playheadStyle { case .block: style = "block"; case .dotted: style = "dotted"; case .none: style = "none" }
        let p = DisplayPrefs(playhead: style, colormap: colormap, intensity: intensity,
                             spectrogram: showSpectrogram, melograph: showMelograph, sargamLines: showSargamLines,
                             labels: showLabels, phonemes: showPhonemes, meter: showMeter, follow: followPlayhead,
                             syllables: showSyllables, syllableOnCurve: syllableTextOnCurve, syllableLane: syllableLane)
        if let data = try? JSONEncoder().encode(p) { UserDefaults.standard.set(data, forKey: Self.prefsKey) }
    }

    // MARK: Editing

    /// Runs one model operation with snapshot undo, then rebuilds score and display and hands
    /// the engine the new score at the same musical position.
    func applyEdit(_ label: String, track: Int? = nil, phrases: Set<Int>? = nil, _ op: (inout Piece) throws -> Void) {
        // A live drag preview shows an uncommitted model; the edit applies to (and undoes back
        // to) the model from before the drag.
        let base = dragBase
        dragBase = nil
        guard var model = base ?? piece?.model else { return }
        let before = model
        do {
            try op(&model)
        } catch {
            lastEditMessage = "\(label): \(error)"
            if base != nil { replaceModel(before) }
            return
        }
        undoStack.append(HistoryStep(label: label, model: before, date: Date()))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        redoStack.removeAll()
        replaceModel(model, changedTrack: track, changedPhrases: Self.widenedForSyllables(phrases, track: track, before: before, after: model))
        isDirty = true
        lastEditMessage = nil
        #if DEBUG
        let problems = newProblems(in: model)
        if !problems.isEmpty { lastEditMessage = "\(label) left \(problems.count) problem(s): \(problems[0])" }
        #endif
    }

    /// On a track that carries the syllable tier, an edit can change phrases beyond the one it
    /// names: the re-projection rewrites legacy fields wherever a syllable now spans, and the
    /// repair can add syllables elsewhere. Redraw every phrase that differs, not only the
    /// named ones. (When the phrase count changed, the caller's set already means "rebuild".)
    static func widenedForSyllables(_ phrases: Set<Int>?, track: Int?, before: Piece, after: Piece) -> Set<Int>? {
        guard var phrases, let t = track, before.phraseGrid.indices.contains(t), after.phraseGrid.indices.contains(t),
              before.phraseGrid[t].count == after.phraseGrid[t].count,
              after.phraseGrid[t].contains(where: { $0.syllables != nil }) else { return phrases }
        for p in after.phraseGrid[t].indices where before.phraseGrid[t][p] != after.phraseGrid[t][p] { phrases.insert(p) }
        return phrases
    }

    // MARK: Drafts (crash safety): every edit writes the model to Application Support; opening a
    // document with a newer draft than the server copy offers to restore it.

    private nonisolated static var draftsDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("studio.swara.idtap/drafts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private nonisolated static func draftURL(forID id: String) -> URL {
        draftsDir.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".json")
    }
    private var draftURL: URL { Self.draftURL(forID: summary.id) }
    /// Draft writes and removals, in order: a write still pending when the piece is saved or
    /// trashed must not bring the draft back after its removal.
    private nonisolated static let draftQueue = DispatchQueue(label: "studio.swara.idtap.drafts", qos: .utility)
    /// Wait until every draft write and removal asked for so far is on disk (quitting, reading).
    nonisolated static func flushDrafts() { draftQueue.sync {} }
    private nonisolated static func removeDraft(at url: URL) {
        draftQueue.async { try? FileManager.default.removeItem(at: url) }
    }
    /// Drop the draft of a piece that is not open (its file went to the Trash, say).
    static func discardDraft(forID id: String) { removeDraft(at: draftURL(forID: id)) }
    nonisolated static func draftExists(forID id: String) -> Bool {
        flushDrafts()
        return FileManager.default.fileExists(atPath: draftURL(forID: id).path)
    }
    /// True when a draft exists that is newer than the copy this document was loaded from.
    var hasDraft: Bool {
        Self.flushDrafts()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: draftURL.path),
              let mod = attrs[.modificationDate] as? Date else { return false }
        if let base = loadedDateModified, mod <= base { return false }
        return true
    }

    private func writeDraft(_ model: Piece) {
        let data = model.toJSON().serializedData()
        let url = draftURL
        Self.draftQueue.async { try? data.write(to: url, options: .atomic) }
    }

    func discardDraft() { Self.removeDraft(at: draftURL) }

    /// Replace the model with the on-disk draft (kept as an undoable step).
    func restoreDraft() {
        Self.flushDrafts()
        guard let data = try? Data(contentsOf: draftURL), let obj = try? JSONValue.parse(data) else { return }
        let draft = Piece.fromJSON(obj, ragaRules: loadedRules)
        applyEdit("Restore draft") { $0 = draft }
    }

    private func replaceModel(_ model: Piece, changedTrack: Int? = nil, changedPhrases: Set<Int>? = nil) {
        writeDraft(model)
        let t = playheadTime
        var rebuilt = LoadedPiece.make(from: model, previous: piece?.description,
                                       changedTrack: changedTrack, changedPhrases: changedPhrases)
        if let d = engine?.recordingDuration, d > rebuilt.duration { rebuilt.duration = d }
        let voiceLayoutChanged = piece?.score.tracks.map(\.instrument) != rebuilt.score.tracks.map(\.instrument)
        piece = rebuilt
        engine?.load(score: rebuilt.score)
        if voiceLayoutChanged { measureVoiceLevel() }
        syncVoices()                     // a track's voice constants are part of the file (and of undo)
        // An undone Add Track leaves the picker on a track that is gone.
        if editingTrack >= model.instrumentation.count { editingTrack = max(0, model.instrumentation.count - 1) }
        let ids = Set(rebuilt.display.trajectories.map(\.id))
        selection = selection.intersection(ids)
        if playheadTime != t { playheadTime = t }
    }

    func undo() {
        // Dots placed but not yet a trajectory come off one at a time first.
        if let prev = pendingUndo.popLast() {
            pendingRedo.append(pendingPoints)
            restorePending(prev)
            return
        }
        guard let current = piece?.model, let prev = undoStack.popLast() else { return }
        redoStack.append(HistoryStep(label: prev.label, model: current, date: prev.date))
        replaceModel(prev.model)
        isDirty = true
    }

    func redo() {
        if let next = pendingRedo.popLast() {
            pendingUndo.append(pendingPoints)
            restorePending(next)
            return
        }
        guard let current = piece?.model, let next = redoStack.popLast() else { return }
        undoStack.append(HistoryStep(label: next.label, model: current, date: next.date))
        replaceModel(next.model)
        isDirty = true
    }

    /// The edit history as the History panel lists it, oldest first: every edit done (`done`)
    /// then every edit undone and still redoable. `position` is how many edits are applied.
    var history: (steps: [(label: String, date: Date)], position: Int) {
        let done = undoStack.map { ($0.label, $0.date) }
        let undone = redoStack.reversed().map { ($0.label, $0.date) }
        return (done + undone, done.count)
    }

    /// Go to the state with the first `position` edits of `history` applied (0 = as far back as
    /// the history goes), in one step for the canvas and the engine.
    func goToHistory(position: Int) {
        guard let current = piece?.model, position != undoStack.count,
              (0...(undoStack.count + redoStack.count)).contains(position) else { return }
        var model = current
        while undoStack.count > position, let prev = undoStack.popLast() {
            redoStack.append(HistoryStep(label: prev.label, model: model, date: prev.date))
            model = prev.model
        }
        while undoStack.count < position, let next = redoStack.popLast() {
            undoStack.append(HistoryStep(label: next.label, model: model, date: next.date))
            model = next.model
        }
        replaceModel(model)
        isDirty = true
    }

    // MARK: Autosave

    /// Unsaved edits are saved every ten minutes, as ⌘S would. Never while a dot is being
    /// dragged, never with problems Save would refuse, and never over a newer server copy: when
    /// the last Save found one, `loadedDateModified` is nil and only a deliberate ⌘S overwrites.
    static let autosaveInterval: TimeInterval = 600
    @ObservationIgnored private var autosaveTimer: Timer?

    private func startAutosave() {
        autosaveTimer?.invalidate()
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: Self.autosaveInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.autosave() }
        }
    }

    func autosave() async {
        guard isDirty, canSave, dragBase == nil, loadedDateModified != nil || localFileURL != nil else { return }
        await save()
        if !isDirty { lastEditMessage = "Autosaved " + Self.timeOfDay(Date()) }
    }

    private static func timeOfDay(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: d)
    }

    private var selectedLocations: [TrajectoryLocation] {
        guard let model = piece?.model else { return [] }
        return selection.compactMap { model.location(ofTrajectory: $0) }
    }

    func deleteSelection() {
        let locs = selectedLocations
        guard !locs.isEmpty else { return }
        // A selection on one track redraws just its phrases; across tracks, everything.
        let tracks = Set(locs.map(\.track))
        applyEdit("Delete", track: tracks.count == 1 ? locs[0].track : nil,
                  phrases: tracks.count == 1 ? Set(locs.map(\.phraseIdx)) : nil) { try $0.deleteTrajectories(at: locs) }
        selection = []
    }

    func insertSilent(left: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit(left ? "Insert silence left" : "Insert silence right", track: loc.track, phrases: [loc.phraseIdx]) {
            if left { try $0.insertSilentTrajectoryLeft(at: loc) } else { try $0.insertSilentTrajectoryRight(at: loc) }
        }
    }

    func insertFixed(left: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit(left ? "Insert fixed left" : "Insert fixed right", track: loc.track, phrases: [loc.phraseIdx]) {
            if left { try $0.insertFixedTrajectoryLeft(at: loc) } else { try $0.insertFixedTrajectoryRight(at: loc) }
        }
    }

    func nudgeSelectedSlope(up: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Slope", track: loc.track, phrases: [loc.phraseIdx]) { try $0.nudgeSlope(at: loc, up ? .up : .down) }
    }

    /// Control points of the single selected trajectory, for the canvas to draw.
    var dragHandles: [DragHandle] {
        if editMode == .meter, let p = piece {
            // Pulses of the meter under the playhead (else the first meter), drawn on the Sa line.
            guard let m = meter(at: playheadTime) ?? meters.first else { return [] }
            let row = log2(max(p.fundamental, 20))
            return m.allPulses.enumerated().map { i, pulse in
                DragHandle(trajectoryID: "meter:\(m.uniqueId):\(pulse.uniqueId)", index: i, time: pulse.realTime, logFreq: row)
            }
        }
        if editMode == .draw {
            return pendingPoints.enumerated().map { DragHandle(trajectoryID: "pending", index: $0.offset, time: $0.element.time, logFreq: $0.element.logFreq) }
        }
        guard selection.count == 1, let id = selection.first, let model = piece?.model,
              let loc = model.location(ofTrajectory: id), let traj = model.trajectory(at: loc),
              traj.id != 12 else { return [] }
        let times = model.dragDotTimes(at: loc)
        var xs = [0.0]
        var acc = 0.0
        for d in traj.durArray ?? [1] { acc += d; xs.append(acc) }
        var handles = zip(times, xs).enumerated().map { i, pair in
            DragHandle(trajectoryID: id, index: i, time: pair.0, logFreq: traj.compute(min(1, max(0, pair.1)), logScale: true))
        }
        if let seg = Self.slopeSegment(traj), times.indices.contains(seg.dots.1) {
            // The orientation dot sits on the curve halfway through its sloped part.
            let t = (times[seg.dots.0] + times[seg.dots.1]) / 2
            let x = (xs[seg.dots.0] + xs[seg.dots.1]) / 2
            handles.append(DragHandle(trajectoryID: "slope:" + id, index: 0, time: t,
                                      logFreq: traj.compute(min(1, max(0, x)), logScale: true), isOrientation: true))
        }
        return handles
    }

    /// The sloped part of a sloped shape: its two end dots, the pitches at them, and whether
    /// it eases out (Sloped Start, Ladle: `id2`) or in (Sloped End, Reverse Ladle: `id3`).
    static func slopeSegment(_ traj: Trajectory) -> (dots: (Int, Int), easesOut: Bool, lf: (Double, Double))? {
        let l = traj.logFreqs
        switch traj.id {
        case 2 where l.count >= 2: return ((0, 1), true, (l[0], l[1]))
        case 3 where l.count >= 2: return ((0, 1), false, (l[0], l[1]))
        case 4 where l.count >= 3: return ((0, 1), true, (l[0], l[1]))
        case 5 where l.count >= 3: return ((1, 2), false, (l[1], l[2]))
        default: return nil
        }
    }

    /// The slope that puts the sloped part's midpoint at `logFreq` (0.1–10).
    static func slope(for traj: Trajectory, logFreq: Double) -> Double? {
        guard let seg = slopeSegment(traj), abs(seg.lf.1 - seg.lf.0) > 1e-6 else { return nil }
        let f = min(max((logFreq - seg.lf.0) / (seg.lf.1 - seg.lf.0), 0.001), 0.999)
        // id2 at x = ½: a + (b − a)(1 − ½^s); id3: a + (b − a)·½^s.
        let s = seg.easesOut ? log(1 - f) / log(0.5) : log(f) / log(0.5)
        return min(max(s, 0.1), 10)
    }

    /// The model from before a dot drag began, while the drag is shown live (nil otherwise).
    @ObservationIgnored private var dragBase: Piece?
    @ObservationIgnored private var lastDragPreview: Date = .distantPast

    /// The dot drag shown live: the move is applied to the model from before the drag and
    /// drawn (not played, not undoable) at most ~40 times a second; `endHandleDrag` commits it.
    /// Dragging a trajectory's dot (or its orientation dot) puts that trajectory in edit.
    private func enterEdit(for handle: DragHandle) {
        let id = handle.trajectoryID.hasPrefix("slope:") ? String(handle.trajectoryID.dropFirst(6)) : handle.trajectoryID
        if editingTrajectoryID != id, selection == [id] { editingTrajectoryID = id }
    }

    func previewHandleDrag(_ handle: DragHandle, time: Double, logFreq: Double) {
        guard !handle.trajectoryID.hasPrefix("meter:"), handle.trajectoryID != "pending" else { return }
        enterEdit(for: handle)
        let now = Date()
        guard now.timeIntervalSince(lastDragPreview) > 1.0 / 40 else { return }
        lastDragPreview = now
        if dragBase == nil { dragBase = piece?.model }
        if handle.trajectoryID.hasPrefix("slope:") {
            let id = String(handle.trajectoryID.dropFirst(6))
            guard var m = dragBase, let loc = m.location(ofTrajectory: id), let traj = m.trajectory(at: loc),
                  let s = Self.slope(for: traj, logFreq: logFreq), (try? m.setSlope(at: loc, s)) != nil else { return }
            piece = LoadedPiece.make(from: m, previous: piece?.description, changedTrack: loc.track, changedPhrases: [loc.phraseIdx],
                                     reusingScore: piece?.score)
            return
        }
        guard var m = dragBase, let loc = m.location(ofTrajectory: handle.trajectoryID) else { return }
        // While dragging, the curve follows the pointer exactly; the Sargam Magnet snaps it to
        // a note only on release.
        var opts = dragDotOptions()
        opts.sargamMagnetLogFreqs = nil
        let r = try? m.moveDragDot(at: loc, dot: handle.index, time: time, logFreq: logFreq, options: opts)
        guard r != nil else { return }
        let phrases = Set([loc.phraseIdx - 1, loc.phraseIdx, loc.phraseIdx + 1].filter { m.phraseGrid[loc.track].indices.contains($0) })
        piece = LoadedPiece.make(from: m, previous: piece?.description, changedTrack: loc.track, changedPhrases: phrases,
                                 reusingScore: piece?.score)
    }

    /// Drop a live preview that is not being committed (a press without a real drag).
    private func cancelDragPreview() {
        guard let base = dragBase else { return }
        dragBase = nil
        replaceModel(base)
    }

    private func dragDotOptions() -> DragDotOptions {
        var opts = DragDotOptions()
        if sargamMagnet, let raga = piece?.model?.raga {
            opts.sargamMagnetLogFreqs = raga.getFrequencies(low: 20, high: 20000).map { log2($0) }
        }
        opts.timeAttachThreshold = timeAttachThreshold
        opts.moveJoinedNeighbours = moveJoinedNeighbours
        return opts
    }

    /// "Simple Multiple" from the right-click menu: the selected trajectory becomes a chain of
    /// `parts` equal bends along its current curve, with a dot at each division to drag.
    func divideSelected(into parts: Int) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Divide into \(parts)", track: loc.track, phrases: [loc.phraseIdx]) { try $0.divideIntoSimpleMultiple(at: loc, parts: parts) }
    }

    /// Double-click in Select: cut the trajectory in two at `time` (one undo step) and edit
    /// the first half with its new end dot, where the halves meet, selected.
    func splitTrajectory(_ id: String, at time: Double) {
        guard isEditable, let loc = piece?.model?.location(ofTrajectory: id) else { return }
        var ids: [String] = []
        applyEdit("Cut in two", track: loc.track, phrases: [loc.phraseIdx]) { ids = try $0.splitTrajectory(at: loc, time: time) }
        guard let first = ids.first else { return }
        selection = [first]
        editingTrajectoryID = first
        if let traj = selectedTrajectory { selectedDot = (traj.durArray?.count ?? 1) }
    }

    /// Split the selected Simple Multiple into separate simple bends, one per segment; the
    /// first becomes the selection.
    func splitSelectedIntoBends() {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        var ids: [String] = []
        applyEdit("Split into Bends", track: loc.track, phrases: [loc.phraseIdx]) { ids = try $0.splitIntoSeparateBends(at: loc) }
        if let first = ids.first { selection = [first] }
    }

    func endHandleDrag(_ handle: DragHandle, time: Double, logFreq: Double) {
        if !handle.trajectoryID.hasPrefix("meter:"), handle.trajectoryID != "pending" { enterEdit(for: handle) }
        if handle.trajectoryID.hasPrefix("slope:") {
            let id = String(handle.trajectoryID.dropFirst(6))
            guard let model = dragBase ?? piece?.model, let loc = model.location(ofTrajectory: id),
                  let traj = model.trajectory(at: loc), let s = Self.slope(for: traj, logFreq: logFreq) else { cancelDragPreview(); return }
            applyEdit("Slope", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setSlope(at: loc, s) }
            return
        }
        if handle.trajectoryID.hasPrefix("meter:") {
            let parts = handle.trajectoryID.split(separator: ":").map(String.init)
            guard parts.count == 3 else { return }
            let delta = time - handle.time
            editMeter(id: parts[1], "Move pulse") { try $0.offsetPulse(parts[2], by: delta) }
            return
        }
        if handle.trajectoryID == "pending" {
            guard pendingPoints.indices.contains(handle.index) else { return }
            var pts = pendingPoints
            pts[handle.index] = TrajectoryPoint(time: time, logFreq: logFreq)
            pendingPoints = pts.sorted { $0.time < $1.time }
            return
        }
        guard let model = dragBase ?? piece?.model, let loc = model.location(ofTrajectory: handle.trajectoryID) else { cancelDragPreview(); return }
        var applied: (time: Double, logFreq: Double)? = nil
        let opts = dragDotOptions()
        let near = Set([loc.phraseIdx - 1, loc.phraseIdx, loc.phraseIdx + 1].filter { model.phraseGrid[loc.track].indices.contains($0) })
        applyEdit("Move point", track: loc.track, phrases: near) { applied = try $0.moveDragDot(at: loc, dot: handle.index, time: time, logFreq: logFreq, options: opts) }
        selectedDot = handle.index
        if let a = applied { auditionPitch(track: loc.track, logFreq: a.logFreq) }
    }

    /// The timeline's width in points, reported by the host view; nil before the first layout.
    var timelinePixelWidth: CGFloat?

    /// The web's `minAttachTrajDur`: 0.05 s at its initial zoom of 165.15 px/s, scaled with the
    /// zoom so the attachment distance stays a constant ~8 px on screen.
    var timeAttachThreshold: Double {
        guard let w = timelinePixelWidth, w > 0, viewport.timeSpan > 0 else { return 0.05 }
        let pxPerSecond = Double(w) / viewport.timeSpan
        return 0.05 * 165.15131294660856 / pxPerSecond
    }

    func clickHandle(_ handle: DragHandle) {
        cancelDragPreview()
        if handle.trajectoryID.hasPrefix("meter:") { seek(to: handle.time); return }
        if handle.isOrientation { return }
        if handle.trajectoryID == "pending" {
            var pts = pendingPoints
            pts.remove(at: handle.index)   // click a pending point to drop it
            pendingPoints = pts
            return
        }
        selectedDot = selectedDot == handle.index ? nil : handle.index
        if let model = piece?.model, let loc = model.location(ofTrajectory: handle.trajectoryID), selectedDot != nil {
            auditionPitch(track: loc.track, logFreq: handle.logFreq)
        }
    }

    /// Arrow keys, in the web's order (TranscriptionLayer.vue handleKeydown): a selected dot is
    /// nudged (⌥ ×5; `sargam` snaps up/down to raga degrees); with one trajectory selected but
    /// no dot, ⌥ nudges its slope and ⇧←/→ selects an end dot; otherwise the view steps by a
    /// tenth of its width or height.
    func arrowKey(_ dir: NudgeDirection, alted: Bool = false, shifted: Bool = false, sargam: Bool = false) {
        let single = selection.count == 1 ? selection.first : nil
        if let id = single, let model = piece?.model, let loc = model.location(ofTrajectory: id) {
            if shifted, dir == .left || dir == .right { selectDot(dir); return }
            if let dot = selectedDot {
                var applied: (time: Double, logFreq: Double)? = nil
                var opts = DragDotOptions()
                opts.timeAttachThreshold = timeAttachThreshold
                opts.meterMagnet = meterMagnet
                opts.moveJoinedNeighbours = moveJoinedNeighbours
                let near = Set([loc.phraseIdx - 1, loc.phraseIdx, loc.phraseIdx + 1].filter { model.phraseGrid[loc.track].indices.contains($0) })
                applyEdit("Nudge", track: loc.track, phrases: near) { applied = try $0.nudgeDragDot(at: loc, dot: dot, dir, alted: alted, sargamMagnet: sargam || sargamMagnet, options: opts) }
                if let a = applied, dir == .up || dir == .down { auditionPitch(track: loc.track, logFreq: a.logFreq) }
                return
            }
            if alted { nudgeSelectedSlope(up: dir == .right || dir == .up); return }
        }
        switch dir {
        case .left: scrollView(byFraction: -0.1)
        case .right: scrollView(byFraction: 0.1)
        case .up: stepScrollVertical(0.2)    // web verticalMoveGraph(0.1) of the (taller) range
        case .down: stepScrollVertical(-0.2)
        }
    }

    /// ⇧← / ⇧→ (web selectDragDot): the first or last dot when none is selected, else the neighbour.
    func selectDot(_ dir: NudgeDirection) {
        let count = dragHandles.count
        guard count > 0 else { return }
        if let d = selectedDot {
            selectedDot = dir == .left ? max(0, d - 1) : min(count - 1, d + 1)
        } else {
            selectedDot = dir == .left ? 0 : count - 1
        }
    }

    /// Tab / ⇧Tab (web selectNextTraj / selectPrevTraj, else moveToNext/PrevPhrase): with one
    /// trajectory selected, select its sounding neighbour on the same string; otherwise jump a phrase.
    func tabKey(backwards: Bool) {
        guard let model = piece?.model, selection.count == 1, let id = selection.first,
              let loc = model.location(ofTrajectory: id) else {
            if backwards { goToPreviousPhrase() } else { goToNextPhrase() }
            return
        }
        let all = model.allTrajectories(track: loc.track, stringIdx: loc.stringIdx).filter { $0.id != 12 }
        guard let i = all.firstIndex(where: { $0.uniqueId == id }) else { return }
        let j = backwards ? i - 1 : i + 1
        guard all.indices.contains(j) else { return }
        selectedDot = nil
        selection = [all[j].uniqueId]
    }

    private func auditionPitch(track: Int, logFreq: Double) {
        let hz = pow(2, logFreq) * pow(2, transpositionCents / 1200)
        audition(track: track, frequency: hz)
    }

    /// Index of the phrase containing `time` on `track`.
    func phraseIndex(at time: Double, track: Int) -> Int? {
        guard let model = piece?.model, model.phraseGrid.indices.contains(track) else { return nil }
        let i = model.phraseIdxFromTime(time, track: track)
        return i >= 0 ? i : nil
    }

    /// Where a division asked for at `time` would land on the editing track (snapped to a
    /// trajectory boundary, or the exact time inside a silence).
    func phraseDivisionTime(at time: Double) -> Double? {
        piece?.model?.phraseDivisionTime(track: editingTrack, at: time)
    }

    func insertPhraseDivision(at time: Double) {
        guard let pIdx = phraseIndex(at: time, track: editingTrack) else { return }
        let track = editingTrack
        applyEdit("Phrase division", track: track) { _ = try $0.insertPhraseDivision(track: track, phraseIdx: pIdx, at: time) }
    }

    func deletePhraseDivision(track: Int, phraseIdx: Int) {
        guard phraseIdx > 0 else { return }
        applyEdit("Delete phrase division", track: track) { try $0.deletePhraseDivision(track: track, phraseIdx: phraseIdx) }
    }
    func toggleSectionStart(track: Int, phraseIdx: Int) {
        guard let m = piece?.model, m.phraseGrid.indices.contains(track), m.phraseGrid[track].indices.contains(phraseIdx) else { return }
        let now = m.phraseGrid[track][phraseIdx].isSectionStart ?? (phraseIdx == 0)
        applyEdit("Section start", track: track) { try $0.setSectionStart(track: track, phraseIdx: phraseIdx, !now) }
    }
    func nudgePhraseDivision(track: Int, phraseIdx: Int, by amount: Int) {
        guard phraseIdx > 0 else { return }
        applyEdit("Nudge phrase division", track: track) { try $0.nudgePhraseDivision(track: track, phraseIdx: phraseIdx, by: amount) }
    }
    func removeChikari(track: Int, near time: Double) {
        guard let model = piece?.model else { return }
        let all = model.allDisplayChikaris(track: track)
        guard let c = all.min(by: { abs($0.time - time) < abs($1.time - time) }), abs(c.time - time) < 0.05 else { return }
        applyEdit("Remove chikari", track: track, phrases: [c.phraseIdx]) { try $0.removeChikari(uniqueId: c.uniqueId) }
    }

    /// Deletes the division that starts the phrase at `time` (merging it into the previous one).
    func deletePhraseDivision(near time: Double) {
        guard let model = piece?.model, model.phraseGrid.indices.contains(editingTrack) else { return }
        let phrases = model.phraseGrid[editingTrack]
        guard let pIdx = phrases.indices.min(by: { abs((phrases[$0].startTime ?? 0) - time) < abs((phrases[$1].startTime ?? 0) - time) }),
              pIdx > 0, abs((phrases[pIdx].startTime ?? 0) - time) < 0.05 else { return }
        let track = editingTrack
        applyEdit("Delete phrase division") { try $0.deletePhraseDivision(track: track, phraseIdx: pIdx) }
    }

    /// The ruler's right-click menu at `time`: start a new phrase there, remove a division near
    /// it (`tolerance` seconds), mark the phrase as a section start, loop or go to the phrase.
    func rulerMenu(time: Double, tolerance: Double) -> [ContextMenuItem] {
        guard let p = piece, let model = p.model, model.phraseGrid.indices.contains(editingTrack) else { return [] }
        let track = editingTrack
        let phrases = model.phraseGrid[track]
        let near = phrases.indices.dropFirst().first { abs((phrases[$0].startTime ?? 0) - time) <= max(tolerance, 0.02) }
        let pIdx = phraseIndex(at: time, track: track)
        var items: [ContextMenuItem] = []
        if isEditable {
            // The division snaps to the nearest trajectory boundary: name where it will go.
            let lands = phraseDivisionTime(at: time)
            let taken = lands.map { l in phrases.contains { abs(($0.startTime ?? 0) - l) < 1e-6 } } ?? true
            let inside = pIdx != nil && time > 0.01 && time < p.duration - 0.01
            let at = lands.map { " (at \(timeString($0 + (p.excerpt?.start ?? 0))))" } ?? ""
            items.append(ContextMenuItem("New Phrase Here\(at)", isEnabled: near == nil && inside && !taken) { [weak self] in
                self?.insertPhraseDivision(at: time)
            })
            if let n = near {
                items.append(ContextMenuItem("Remove This Division (join phrases \(n) and \(n + 1))") { [weak self] in
                    self?.deletePhraseDivision(track: track, phraseIdx: n)
                })
            }
            if let i = pIdx {
                let on = phrases[i].isSectionStart ?? (i == 0)
                items.append(ContextMenuItem("Phrase \(i + 1) Starts a Section", isChecked: on) { [weak self] in
                    self?.toggleSectionStart(track: track, phraseIdx: i)
                })
            }
            items.append(.separator)
        }
        if let i = pIdx {
            let start = phrases[i].startTime ?? 0
            let end = i + 1 < phrases.count ? (phrases[i + 1].startTime ?? p.duration) : p.duration
            items.append(ContextMenuItem("Loop Phrase \(i + 1)") { [weak self] in
                self?.loopStart = start; self?.loopEnd = end; self?.loopEnabled = true
            })
            items.append(ContextMenuItem("Go to Start of Phrase \(i + 1)") { [weak self] in self?.seek(to: start) })
        }
        items.append(ContextMenuItem("Move Playhead Here") { [weak self] in self?.seek(to: time) })
        if isEditable, editMode != .phraseDivisions {
            items.append(.separator)
            items.append(ContextMenuItem("Edit Phrases (Phrases tool, ⌘3)") { [weak self] in self?.editMode = .phraseDivisions })
        }
        if isEditable {
            items.append(.separator)
            items.append(ContextMenuItem("Transcription Info…  (⌘I)") { [weak self] in self?.showInfo = true })
        }
        return items
    }

    func backgroundClick(time: Double, logFreq: Double) {
        switch editMode {
        case .select:
            selection = []
            seek(to: time)
        case .phraseDivisions:
            insertPhraseDivision(at: time)
        case .chikaris:
            insertChikari(at: time)
        case .meter:
            break   // the canvas draws the region and reports it through onRegionChange
        case .draw:
            guard drawStyle == .dots else { return }   // Curve draws by dragging
            if pendingPoints.isEmpty, !selection.isEmpty { selection = [] }   // a new drawing starts
            pendingPoints = (pendingPoints + [TrajectoryPoint(time: time, logFreq: logFreq)]).sorted { $0.time < $1.time }
            auditionPitch(track: editingTrack, logFreq: logFreq)
            if let n = Self.referenceDotCount(drawShapeID), pendingPoints.count >= n { commitPendingPoints() }
        }
    }

    /// Commit the pending points as a new trajectory of `drawShapeID` on the editing track.
    func commitPendingPoints() {
        guard pendingPoints.count >= 2 else { lastEditMessage = "Click at least two points"; return }
        if insertDrawn(pendingPoints, id: drawShapeID, label: "Draw trajectory") { resetPending() }
    }

    /// Draw ▸ Curve: a freehand stroke's key points (left to right) become one trajectory: a
    /// Fixed note when it stays on one pitch, a simple Bend for two points, else a Simple
    /// Multiple through them. Points closer than 30 ms are merged.
    func commitCurve(_ raw: [(time: Double, logFreq: Double)]) {
        guard editMode == .draw, drawStyle == .curve, isEditable else { return }
        // One stroke is one trajectory: the simplest shape that follows the hand's wobble (#12).
        let stroke = raw.map { TrajectoryPoint(time: $0.time, logFreq: $0.logFreq) }
        guard let fit = StrokeFit.fit(stroke), fit.points.last!.time - fit.points[0].time >= 0.03 else {
            lastEditMessage = "Draw a longer curve"; return
        }
        let pts = fit.points, id = fit.id
        _ = insertDrawn(pts, id: id, label: "Draw curve")
    }

    /// Draw: the free ends on the editing track and string, those with nothing sounding right
    /// after them (so a new trajectory fits there). A drag from one sketches the next.
    var drawAnchors: [SIMDPoint] {
        guard editMode == .draw, isEditable, pendingPoints.isEmpty, let d = piece?.display else { return [] }
        let mine = d.trajectories.filter { $0.track == editingTrack && $0.string == editingString && !$0.isSilent }
        let starts = mine.compactMap { $0.points.first?.t }.sorted()
        let end = piece?.duration ?? .infinity
        return mine.compactMap { tr in
            guard let last = tr.points.last, last.t < end - 0.03 else { return nil }
            // Something starting at this end (within a millisecond) leaves no room.
            var lo = 0, hi = starts.count
            while lo < hi { let m = (lo + hi) / 2; if starts[m] < last.t - 1e-3 { lo = m + 1 } else { hi = m } }
            if lo < starts.count, starts[lo] <= last.t + 1e-3 { return nil }
            return last
        }
    }

    /// A drag from a free end: the next trajectory, starting exactly at that end and following
    /// the stroke (fitted like a drawn curve, `StrokeFit`).
    func commitStroke(from anchor: SIMDPoint, _ raw: [(time: Double, logFreq: Double)]) {
        guard editMode == .draw, isEditable else { return }
        var stroke = [TrajectoryPoint(time: anchor.t, logFreq: anchor.lf)]
        stroke += raw.filter { $0.time > anchor.t + 1e-4 }.map { TrajectoryPoint(time: $0.time, logFreq: $0.logFreq) }
        guard stroke.count >= 2, var fit = StrokeFit.fit(stroke), fit.points.last!.time - anchor.t >= 0.03 else {
            lastEditMessage = "Drag further to the right to draw the next trajectory"; return
        }
        // It starts on the end it was pulled from, exactly, so the two join.
        fit.points[0] = TrajectoryPoint(time: anchor.t, logFreq: anchor.lf)
        if fit.id == 0 { fit.points = fit.points.map { TrajectoryPoint(time: $0.time, logFreq: anchor.lf) } }
        _ = insertDrawn(fit.points, id: fit.id, label: "Draw from an end")
    }

    /// One drawn trajectory on the editing track, as one undo step; it becomes the selection.
    @discardableResult
    private func insertDrawn(_ pts: [TrajectoryPoint], id: Int, label: String) -> Bool {
        let track = editingTrack
        var opts = NewTrajectoryOptions()
        opts.stringIdx = editingString
        opts.pluck = drawPluck
        opts.dampen = drawDampen
        var made: TrajectoryLocation? = nil
        applyEdit(label) { made = try $0.insertTrajectory(track: track, points: pts, id: id, options: opts) }
        if let loc = made, let t = piece?.model?.trajectory(at: loc) { selection = [t.uniqueId] }
        drawSelectionPicked = false
        return made != nil
    }

    func clearPendingPoints() { resetPending() }

    /// Escape: out of whatever is going on, in one press. Drops pending Draw points, the
    /// selected dot and the selection, and returns to the Select tool.
    func escapeKey() {
        resetPending()
        selectedDot = nil
        editingTrajectoryID = nil
        selection = []
        if editMode != .select { editMode = .select }
    }

    /// The loop as the canvas draws it.
    var loopRegion: (Double, Double)? { loopEnabled && loopEnd > loopStart ? (loopStart, loopEnd) : nil }

    /// A region drawn on the timeline or the time axis becomes the loop (nil clears it).
    func regionChanged(_ r: (Double, Double)?) {
        if let r {
            loopStart = r.0
            loopEnd = r.1
            loopEnabled = true
        } else {
            loopEnabled = false
        }
    }

    func hover(time: Double, logFreq: Double, trajectory: DisplayTrajectory?) {
        guard let p = piece else { tooltipText = nil; return }
        let hz = pow(2, logFreq)
        let cents = 1200 * (logFreq - log2(p.fundamental))
        var lines = [String(format: "%@  %.1f Hz  %+.0f¢ from Sa", timeString(time + (p.excerpt?.start ?? 0)), hz, cents)]
        if let t = trajectory, !t.isSilent, let m = p.model, let loc = m.location(ofTrajectory: t.id), let traj = m.trajectory(at: loc) {
            var d = "\(traj.name)  \(String(format: "%.2f s", traj.durTot))"
            if let v = traj.vowel { d += "  vowel \(v)" }
            if let c = traj.startConsonant { d += "  \(c)-" }
            if let c = traj.endConsonant { d += "  -\(c)" }
            lines.append(d)
            lines.append(traj.pitches.map { pitchNotation.name($0, octave: true) }.joined(separator: " "))
        }
        tooltipText = lines.joined(separator: "\n")
    }

    private func timeString(_ t: Double) -> String {
        let m = Int(t) / 60, s = Int(t) % 60, cs = Int((t - floor(t)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }

    func copySelection() {
        let locs = selectedLocations
        guard !locs.isEmpty, let model = piece?.model else { return }
        do { clipboard = try model.copyTrajectories(at: locs); lastEditMessage = "Copied \(locs.count)" }
        catch { lastEditMessage = "Copy: \(error)" }
    }

    func pasteAtPlayhead() {
        guard let clip = clipboard else { return }
        let track = editingTrack, t = playheadTime, str = editingString
        var pasted: [TrajectoryLocation] = []
        applyEdit("Paste") { pasted = try $0.pasteTrajectories(clip, track: track, at: t, stringIdx: str) }
        if !pasted.isEmpty, let model = piece?.model {
            selection = Set(pasted.compactMap { model.trajectory(at: $0)?.uniqueId })
        }
    }

    func insertChikari(at time: Double) {
        guard let pIdx = phraseIndex(at: time, track: editingTrack) else { return }
        let track = editingTrack
        applyEdit("Chikari", track: track, phrases: [pIdx]) { _ = try $0.insertChikari(track: track, phraseIdx: pIdx, at: time) }
    }

    func removeChikari(near time: Double) {
        guard let model = piece?.model else { return }
        let all = model.allDisplayChikaris(track: editingTrack)
        guard let c = all.min(by: { abs($0.time - time) < abs($1.time - time) }), abs(c.time - time) < 0.05 else { return }
        applyEdit("Remove chikari") { try $0.removeChikari(uniqueId: c.uniqueId) }
    }

    func retypeSelected(to id: Int) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Change type", track: loc.track, phrases: [loc.phraseIdx]) { try $0.retypeTrajectory(at: loc, to: id) }
    }

    /// The single selected trajectory's model value, if any.
    var selectedTrajectory: Trajectory? {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return nil }
        return piece?.model?.trajectory(at: loc)
    }

    func setVibratoSelected(_ v: VibratoObject) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Vibrato", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setVibrato(at: loc, v) }
    }

    func setSlopeSelected(_ v: Double) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Slope", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setSlope(at: loc, v) }
    }

    /// TrajSelectPanel's ↑/↓: move every dot of the selected trajectory by an octave.
    func shiftSelectedOctave(_ delta: Int) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1, let model = piece?.model else { return }
        let n = model.dragDotTimes(at: loc).count
        applyEdit("Octave", track: loc.track, phrases: [loc.phraseIdx]) { p in
            for i in 0..<n {
                let times = p.dragDotTimes(at: loc)
                guard i < times.count, let t = p.trajectory(at: loc) else { break }
                var xs = [0.0]; var acc = 0.0
                for d in t.durArray ?? [1] { acc += d; xs.append(acc) }
                let lf = t.compute(min(1, max(0, xs[i])), logScale: true) + Double(delta)
                try p.moveDragDot(at: loc, dot: i, time: times[i], logFreq: lf)
            }
        }
    }

    func setDampenSelected(_ on: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Dampen", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setDampen(at: loc, on) }
    }

    /// pluckBoolEmit: a pluck at the start of the trajectory, or none.
    func setPluckSelected(_ on: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Pluck", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setPluck(at: loc, on) }
    }

    func setVowelSelected(_ v: String) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit("Vowel", track: loc.track, phrases: [loc.phraseIdx]) { try $0.setVowel(at: loc, v) }
    }

    func setConsonantSelected(_ c: String?, start: Bool) {
        guard let loc = selectedLocations.first, selectedLocations.count == 1 else { return }
        applyEdit(start ? "Start consonant" : "End consonant", track: loc.track, phrases: [loc.phraseIdx]) {
            if start { try $0.setStartConsonant(at: loc, c) } else { try $0.setEndConsonant(at: loc, c) }
        }
    }

    // MARK: Formants panel

    /// Why the Formants panel has nothing to edit, or nil when it has: it edits the editing track.
    var formantProblem: String? {
        guard let model = piece?.model else { return "Open a transcription to draw its formants." }
        guard model.instrumentation.indices.contains(editingTrack), model.instrumentation[editingTrack].isVocal else {
            return "Formants are for vocal tracks: choose one in the Track menu of the editor bar."
        }
        return nil
    }

    /// The editing track's drawn formants and voice constants.
    var formantTrack: FormantTrack { piece?.model?.formantTrack(editingTrack) ?? FormantTrack() }

    /// Replaces the editing track's drawn formants and voice constants: one undoable edit.
    func setFormantTrack(_ ft: FormantTrack, label: String) {
        let t = editingTrack
        guard formantProblem == nil, ft != formantTrack else { return }
        applyEdit(label, track: t) { try $0.setFormantTrack(t, ft) }
    }

    /// The voice the track is sung in: its own constants if the file sets them, else the voice preset (or
    /// IDTAP's default voice).
    func voice(forTrack t: Int) -> VocalVoice {
        if let v = piece?.model?.formantTrack(t).voice {
            return VocalVoice(openPhase: v.openPhase, tiltDb: v.tiltDb, tractScale: v.tractScale, bandwidthScale: v.bandwidthScale)
        }
        return (useRecordingVoice ? recordingVoice : nil) ?? .neutral
    }

    /// The voice preset's constants (or the default voice's), for the panel's "Back to preset".
    var presetVoice: VocalVoice { (useRecordingVoice ? recordingVoice : nil) ?? .neutral }

    /// The voice's own F1–F3 over the whole editing track (no drawn formants): Hz per 10 ms frame before
    /// the tract scale (as lanes hold them), 0 where it does not sing.
    struct VoiceFormants: Equatable {
        var input: VocalPart
        var voice: VocalVoice
        var hz: [[Double]]
    }
    @ObservationIgnored private var voiceFormantsCache: VoiceFormants?

    /// Measured in stretches of a minute (the voice's rows for the whole track at once can be large).
    var voiceFormants: VoiceFormants? {
        guard formantProblem == nil, let part = piece?.score.tracks[safe: editingTrack]?.vocal?.withoutFormantEdits(),
              let engine else { return nil }
        let v = voice(forTrack: editingTrack)
        if let c = voiceFormantsCache, c.voice == v, c.input == part { return c }
        let n = part.f0.count
        var hz = [[Double]](repeating: [Double](repeating: 0, count: n), count: 3)
        let chunk = 60.0, total = Double(n) / VocalPart.frameRate
        var from = 0.0
        while from < total {
            let to = min(total, from + chunk)
            let clip = part.clip(from: from, to: to)
            if let r = engine.vocalBaseRows(clip, track: editingTrack) {
                let f = VocalFormants.formants(rows: r.rows, frames: r.frames)
                let k0 = Int((part.clipOrigin(from: from) * VocalPart.frameRate).rounded())
                for k in 0..<r.frames where clip.f0.indices.contains(k) && clip.f0[k] > 0 {
                    let g = k0 + k
                    guard g >= 0, g < n, g < Int((to * VocalPart.frameRate).rounded()) else { continue }
                    for q in 0..<3 where f[q][k] > 0 { hz[q][g] = f[q][k] / v.tractScale }
                }
            }
            from = to
        }
        let c = VoiceFormants(input: part, voice: v, hz: hz)
        voiceFormantsCache = c
        return c
    }

    /// The notes' boundaries on the editing track: where the voice's own formants are cut.
    var formantBreaks: [Double] { Array(Set(voiceFormants?.input.spans.flatMap { [$0.start, $0.end] } ?? [])).sorted() }

    /// The editing track's lanes as the Formants panel shows them: drawn trajectories, and the voice's own
    /// formants fitted into trajectories wherever nothing is drawn; the three lanes have their points at the
    /// same times (FormantTrack.shown).
    var formantLanes: [FormantLane] { formantTrack.shown(voice: voiceFormants?.hz, breaks: formantBreaks) }

    /// Commits the three lanes as shown (drawn and fitted trajectories): the drawn ones, and fitted ones an
    /// edit touched or joined, are kept; the rest stays the voice's own. One undoable edit.
    func commitFormantLanes(_ shown: [FormantLane], label: String) {
        var ft = formantTrack
        ft.lanes = FormantTrack.kept(shown, voice: voiceFormants?.hz, breaks: formantBreaks)
        setFormantTrack(ft, label: label)
    }

    /// A stretch of a track sung offline, edits applied, and the engine's rate (for the app's checks).
    func renderVocal(_ part: VocalPart, track: Int) -> (samples: [Float], rate: Double)? {
        guard let engine else { return nil }
        return (engine.renderVocal(part, track: track), engine.sampleRate)
    }

    /// The voice's own rows for a stretch of a track (for the app's checks).
    func vocalBaseRows(_ part: VocalPart, track: Int) -> (rows: [Double], frames: Int)? { engine?.vocalBaseRows(part, track: track) }

    /// Plays [from, to] seconds of the editing track's voice, drawn formants and all, over whatever is playing.
    func auditionFormants(from: Double, to: Double) {
        guard let part = piece?.score.tracks[safe: editingTrack]?.vocal else { return }
        engine?.auditionVocal(part.clip(from: max(0, from), to: to), track: editingTrack)
    }

    /// The engine's voice for each vocal track, as last set (so an edit that leaves them alone does not
    /// measure the voice level again).
    @ObservationIgnored private var appliedVoices: [Int: VocalVoice] = [:]

    /// The vocal tracks get their voices (the file's constants, the preset, or the default), when they changed.
    func syncVoices() {
        guard let tracks = piece?.score.tracks else { return }
        var want: [Int: VocalVoice] = [:]
        for (i, t) in tracks.enumerated() where t.instrument == .vocalMale || t.instrument == .vocalFemale { want[i] = voice(forTrack: i) }
        if want != appliedVoices { applyVoice() }
    }

    func toggleSectionStart(near time: Double) {
        guard let model = piece?.model, model.phraseGrid.indices.contains(editingTrack) else { return }
        let phrases = model.phraseGrid[editingTrack]
        guard let pIdx = phrases.indices.min(by: { abs((phrases[$0].startTime ?? 0) - time) < abs((phrases[$1].startTime ?? 0) - time) }),
              abs((phrases[pIdx].startTime ?? 0) - time) < 0.05 else { return }
        let track = editingTrack
        let now = phrases[pIdx].isSectionStart ?? (pIdx == 0)
        applyEdit("Section start") { try $0.setSectionStart(track: track, phraseIdx: pIdx, !now) }
    }

    func nudgePhraseDivision(near time: Double, by amount: Int) {
        guard let model = piece?.model, model.phraseGrid.indices.contains(editingTrack) else { return }
        let phrases = model.phraseGrid[editingTrack]
        guard let pIdx = phrases.indices.min(by: { abs((phrases[$0].startTime ?? 0) - time) < abs((phrases[$1].startTime ?? 0) - time) }),
              pIdx > 0, abs((phrases[pIdx].startTime ?? 0) - time) < 0.05 else { return }
        let track = editingTrack
        applyEdit("Nudge phrase division") { try $0.nudgePhraseDivision(track: track, phraseIdx: pIdx, by: amount) }
    }

    // MARK: Phrase and section labels

    /// Index of the phrase under the playhead on the editing track.
    var currentPhraseIdx: Int? { phraseIndex(at: playheadTime, track: editingTrack) }
    var currentPhrase: Phrase? {
        guard let i = currentPhraseIdx, let m = piece?.model, m.phraseGrid.indices.contains(editingTrack),
              m.phraseGrid[editingTrack].indices.contains(i) else { return nil }
        return m.phraseGrid[editingTrack][i]
    }
    var currentSectionIdx: Int? {
        guard let i = currentPhraseIdx, let m = piece?.model else { return nil }
        return Self.containingSection(m, track: editingTrack, phraseIdx: i)
    }
    /// The section a phrase belongs to (sIdxFromPIdx): last section start at or before it.
    static func containingSection(_ m: Piece, track: Int, phraseIdx: Int) -> Int? {
        let starts = m.sectionStartsGridComputed
        guard starts.indices.contains(track) else { return nil }
        return starts[track].lastIndex { phraseIdx >= $0 } ?? 0
    }
    /// The section categorisation JSON of the current section (group → key → Bool).
    var currentSectionCategorization: [String: JSONValue]? {
        guard let s = currentSectionIdx, let m = piece?.model, m.sectionCatGrid.indices.contains(editingTrack),
              m.sectionCatGrid[editingTrack].indices.contains(s) else { return nil }
        return m.sectionCatGrid[editingTrack][s].objectValue
    }
    static let sectionTopLevels = ["Pre-Chiz Alap", "Alap", "Composition", "Improvisation", "Other", "None"]

    func setPhraseCategory(_ group: PhraseCategoryGroup, _ key: String, _ on: Bool) {
        guard let i = currentPhraseIdx else { return }
        let t = editingTrack
        applyEdit("Phrase label") { try $0.setPhraseCategory(track: t, phraseIdx: i, group, key, on) }
    }
    func setAdHocPhraseCategory(index: Int, _ value: String) {
        guard let i = currentPhraseIdx else { return }
        let t = editingTrack
        applyEdit("Phrase label") { try $0.setAdHocPhraseCategory(track: t, phraseIdx: i, index: index, value) }
    }
    func setSectionTopLevel(_ level: String) {
        guard let s = currentSectionIdx else { return }
        let t = editingTrack
        applyEdit("Section label") { try $0.setSectionTopLevel(track: t, sectionIdx: s, level) }
    }
    func setSectionChoice(group: String, choice: String) {
        guard let s = currentSectionIdx else { return }
        let t = editingTrack
        applyEdit("Section label") { try $0.setSectionChoice(track: t, sectionIdx: s, group: group, choice: choice) }
    }

    // MARK: Tuning

    var ragaDegreeLetters: [String] { piece?.model?.raga.sargamLetters ?? [] }
    func centsDeviation(at i: Int) -> Double { piece?.model?.raga.centsDeviation(at: i) ?? 0 }
    func setSaFrequency(_ hz: Double) { applyEdit("Sa frequency") { try $0.setSaFrequency(hz) } }
    func setCentsDeviation(at i: Int, _ cents: Double) { applyEdit("Tuning") { try $0.setRagaCentsDeviation(at: i, cents: cents) } }
    func resetTunings() { applyEdit("Reset tuning") { $0.resetRagaTunings() } }

    // MARK: Assemblages

    var assemblages: [Assemblage] { (try? piece?.model?.assemblages()) ?? [] }
    var selectedAssemblageID: String?
    var selectedAssemblage: Assemblage? { assemblages.first { $0.id == selectedAssemblageID } }

    func createAssemblage(name: String) {
        let t = editingTrack
        var made: String? = nil
        applyEdit("New assemblage") { made = try $0.createAssemblage(track: t, name: name) }
        if let id = made { selectedAssemblageID = id }
    }
    func deleteAssemblage(id: String) { applyEdit("Delete assemblage") { try $0.deleteAssemblage(id: id) }; if selectedAssemblageID == id { selectedAssemblageID = nil } }
    func renameAssemblage(id: String, _ name: String) { applyEdit("Rename assemblage") { try $0.renameAssemblage(id: id, name) } }
    func addStrand(to id: String, label: String) { applyEdit("Add strand") { _ = try $0.addStrand(toAssemblage: id, label: label) } }
    func removeStrand(from id: String, strandId: String) { applyEdit("Remove strand") { try $0.removeStrand(fromAssemblage: id, strandId: strandId) } }
    func renameStrand(in id: String, strandId: String, _ label: String) { applyEdit("Rename strand") { try $0.renameStrand(inAssemblage: id, strandId: strandId, label) } }
    /// Adds the phrase under the playhead to the assemblage (loose, or into a strand).
    func addCurrentPhrase(to id: String, strandId: String?) {
        guard let ph = currentPhrase else { return }
        applyEdit("Add phrase") { try $0.addPhrase(toAssemblage: id, phraseId: ph.uniqueId, strandId: strandId) }
    }
    func movePhrase(in id: String, phraseId: String, toStrand strandId: String?) {
        applyEdit("Move phrase") { try $0.movePhrase(inAssemblage: id, phraseId: phraseId, toStrand: strandId) }
    }
    func removePhrase(from id: String, phraseId: String) {
        applyEdit("Remove phrase") { try $0.removePhrase(fromAssemblage: id, phraseId: phraseId) }
    }
    func phraseTitle(_ phraseId: String) -> String {
        guard let m = piece?.model else { return phraseId }
        for track in m.phraseGrid { if let i = track.firstIndex(where: { $0.uniqueId == phraseId }) { return "Phrase \(i + 1)" } }
        return phraseId
    }
    func seekToPhrase(_ phraseId: String) {
        guard let m = piece?.model else { return }
        for track in m.phraseGrid { if let ph = track.first(where: { $0.uniqueId == phraseId }) { seek(to: ph.startTime ?? 0); return } }
    }

    // MARK: Analysis

    var queryAnswers: [QueryAnswer] = []
    var queryMessage: String?

    func runQuery(_ options: QueryOptions) {
        guard let model = piece?.model else { return }
        var o = options
        o.instrumentIdx = min(editingTrack, max(0, model.phraseGrid.count - 1))
        do {
            let q = try Query(piece: model, options: o)
            queryAnswers = q.queryAnswers
            queryMessage = "\(queryAnswers.count) matches"
        } catch {
            queryAnswers = []
            queryMessage = "\(error)"
        }
    }

    // MARK: Meters

    var meters: [Meter] { piece?.model?.meters ?? [] }

    func addMeter(tala: String, tempo: Double, repetitions: Int, startTime: Double? = nil) {
        guard let m = Meter.fromTala(tala, startTime: startTime ?? playheadTime, tempo: tempo, repetitions: max(1, repetitions)) else {
            lastEditMessage = "Unknown tala \(tala)"; return
        }
        applyEdit("Add meter", track: 0, phrases: []) { try $0.addMeter(m) }
    }

    func removeMeter(id: String) {
        applyEdit("Remove meter", track: 0, phrases: []) { try $0.removeMeter(id: id) }
    }

    /// Edit one meter by value and write it back.
    func editMeter(id: String, _ label: String, _ op: (inout Meter) throws -> Void) {
        guard var m = meters.first(where: { $0.uniqueId == id }) else { return }
        do { try op(&m) } catch { lastEditMessage = "\(label): \(error)"; return }
        applyEdit(label, track: 0, phrases: []) { try $0.updateMeter(m) }
    }

    /// Meter mode's ruler: every pulse of the meters in view (with a little margin), as cycle
    /// (level 0, "3"), beat (level 1, "3.2") or subdivision ticks. Read from the model, so the
    /// ruler follows a dragged pulse.
    var meterRulerTicks: [MeterRulerTick] {
        let lo = viewport.timeStart - viewport.timeSpan * 0.1, hi = viewport.timeEnd + viewport.timeSpan * 0.1
        var out: [MeterRulerTick] = []
        for m in meters where m.startTime <= hi && m.startTime + m.durTot >= lo {
            let perCycle = max(1, m.getPulsesPerCycle())
            for (i, pulse) in m.allPulses.enumerated() where pulse.realTime >= lo && pulse.realTime <= hi && pulse.corporeal {
                let pos = m.pulseIndexToHierarchicalPosition(i)
                let cycle = i / perCycle + 1
                let deepest = pos.lastIndex { $0 != 0 }
                let level = deepest.map { $0 + 1 } ?? 0
                let label: String
                switch level {
                case 0: label = "\(cycle)"
                default: label = ([cycle] + pos.prefix(level).map { $0 + 1 }).map(String.init).joined(separator: ".")
                }
                out.append(MeterRulerTick(time: pulse.realTime, level: level, label: label))
            }
        }
        return out
    }

    /// The meter whose span contains `time`, if any.
    func meter(at time: Double) -> Meter? {
        meters.first { time >= $0.startTime && time <= $0.startTime + $0.durTot }
    }

    private var selectedTrajectoryIsVocal: Bool {
        guard let model = piece?.model, let loc = selectedLocations.first,
              model.instrumentation.indices.contains(loc.track) else { return false }
        return model.instrumentation[loc.track] == .vocalM || model.instrumentation[loc.track] == .vocalF
    }

    func markerClick(_ marker: DisplayMarker) {
        if marker.kind == .phraseDivision || marker.kind == .sectionStart, editMode == .phraseDivisions {
            if let p = marker.phraseIdx { deletePhraseDivision(track: marker.layer, phraseIdx: p) }
            else { deletePhraseDivision(near: marker.time) }
        } else if marker.kind == .chikari, editMode == .chikaris {
            removeChikari(track: marker.layer, near: marker.time)
        } else if marker.kind == .syllable, let anchor = marker.trajectoryID {
            // A syllable is selected by clicking it (its diamond, or its box in the line along
            // the bottom): all the notes it holds are selected, and the Syllables panel edits it.
            if editingTrack != marker.layer { editingTrack = marker.layer }
            selectSyllable(anchor: anchor)
            if isEditable, piece?.model?.syllableEditingRefusal(track: marker.layer) == nil { showSyllablePanel = true }
        } else {
            seek(to: marker.time)
        }
    }

    func contextMenu(trajectory: DisplayTrajectory?, marker: DisplayMarker?, time: Double, logFreq: Double) -> [ContextMenuItem] {
        guard isEditable, let model = piece?.model else { return [] }
        var items: [ContextMenuItem] = []
        if let traj = trajectory, !traj.isSilent, let loc = model.location(ofTrajectory: traj.id), let t = model.trajectory(at: loc) {
            let id = traj.id
            let sel: () -> Void = { [weak self] in self?.selectTrajectory(id, extend: false) }
            items.append(ContextMenuItem("Select") { sel() })
            items.append(.separator)
            items.append(.submenu("Change Type", Trajectory.names.enumerated().filter { $0.offset != 12 }.map { idx, name in
                ContextMenuItem(name, isChecked: idx == t.id) { [weak self] in sel(); self?.retypeSelected(to: idx) }
            }))
            // Divide the curve into a chain of equal bends (Bend: Simple Multiple), keeping its
            // shape, so each division gets a dot to drag.
            if !Piece.isArticulatedSitarShape(t.id) {
                items.append(.submenu("Divide into Simple Multiple", [2, 3, 4, 5, 6, 7, 8].map { n in
                    ContextMenuItem("\(n) Parts") { [weak self] in sel(); self?.divideSelected(into: n) }
                }))
            }
            // A chain of bends becomes that many separate bends, each with its own dots.
            if t.id == 6, t.pitches.count >= 3 {
                items.append(ContextMenuItem("Split into \(t.pitches.count - 1) Separate Bends") { [weak self] in sel(); self?.splitSelectedIntoBends() })
            }
            let isVocal = model.instrumentation.indices.contains(loc.track) &&
                (model.instrumentation[loc.track] == .vocalM || model.instrumentation[loc.track] == .vocalF)
            // Every tradition's syllables are edited in the Syllables panel, once the piece names
            // its tradition. The vowel and consonant menus below stay on Hindi pieces, named or
            // not (they edit through the syllable tier where there is one).
            if isVocal && model.syllableEditingRefusal(track: loc.track) == nil {
                items.append(ContextMenuItem("Edit Syllable…") { [weak self] in sel(); self?.showSyllablePanel = true })
            }
            if isVocal && model.legacyPhonemeEditorsShown && model.legacyPhonemeEditorsAvailable {
                items.append(.submenu("Vowel", Trajectory.vIsos.map { v in
                    ContextMenuItem(v, isChecked: t.vowel == v) { [weak self] in sel(); self?.setVowelSelected(v) }
                }))
                let cons = [ContextMenuItem("None", isChecked: t.startConsonant == nil) { [weak self] in sel(); self?.setConsonantSelected(nil, start: true) }]
                    + Trajectory.cIsos.map { c in ContextMenuItem(c, isChecked: t.startConsonant == c) { [weak self] in sel(); self?.setConsonantSelected(c, start: true) } }
                items.append(.submenu("Start Consonant", cons))
                let ends = [ContextMenuItem("None", isChecked: t.endConsonant == nil) { [weak self] in sel(); self?.setConsonantSelected(nil, start: false) }]
                    + Trajectory.cIsos.map { c in ContextMenuItem(c, isChecked: t.endConsonant == c) { [weak self] in sel(); self?.setConsonantSelected(c, start: false) } }
                items.append(.submenu("End Consonant", ends))
            } else if !isVocal {
                let damp = t.articulations.values.contains { $0.name == "dampen" }
                items.append(ContextMenuItem("Dampen", isChecked: damp) { [weak self] in sel(); self?.setDampenSelected(!damp) })
            }
            items.append(.separator)
            items.append(ContextMenuItem("Insert Silence Left") { [weak self] in sel(); self?.insertSilent(left: true) })
            items.append(ContextMenuItem("Insert Silence Right") { [weak self] in sel(); self?.insertSilent(left: false) })
            items.append(ContextMenuItem("Insert Fixed Left") { [weak self] in sel(); self?.insertFixed(left: true) })
            items.append(ContextMenuItem("Insert Fixed Right") { [weak self] in sel(); self?.insertFixed(left: false) })
            items.append(.separator)
            items.append(ContextMenuItem("Delete Trajectory") { [weak self] in sel(); self?.deleteSelection() })
        } else if let m = marker, m.kind == .phraseDivision || m.kind == .sectionStart {
            let track = m.layer
            let pIdx = m.phraseIdx ?? phraseIndex(at: m.time + 1e-6, track: track) ?? 0
            items.append(ContextMenuItem("Toggle Section Start") { [weak self] in self?.toggleSectionStart(track: track, phraseIdx: pIdx) })
            items.append(ContextMenuItem("Nudge Division Left (one trajectory)", isEnabled: pIdx > 0) { [weak self] in self?.nudgePhraseDivision(track: track, phraseIdx: pIdx, by: -1) })
            items.append(ContextMenuItem("Nudge Division Right (one trajectory)", isEnabled: pIdx > 0) { [weak self] in self?.nudgePhraseDivision(track: track, phraseIdx: pIdx, by: 1) })
            items.append(.separator)
            items.append(ContextMenuItem("Delete Phrase Division", isEnabled: pIdx > 0) { [weak self] in self?.deletePhraseDivision(track: track, phraseIdx: pIdx) })
        } else if let m = marker, m.kind == .meterPulse, let meter = meter(at: m.time) {
            let id = meter.uniqueId
            items.append(ContextMenuItem("Tempo +1 bpm") { [weak self] in self?.editMeter(id: id, "Tempo") { try $0.adjustTempo($0.tempo + 1) } })
            items.append(ContextMenuItem("Tempo −1 bpm") { [weak self] in self?.editMeter(id: id, "Tempo") { try $0.adjustTempo(max(1, $0.tempo - 1)) } })
            items.append(ContextMenuItem("Start +0.05 s") { [weak self] in self?.editMeter(id: id, "Start") { try $0.adjustStartTime(0.05) } })
            items.append(ContextMenuItem("Start −0.05 s") { [weak self] in self?.editMeter(id: id, "Start") { try $0.adjustStartTime(-0.05) } })
            items.append(ContextMenuItem("Add a Cycle") { [weak self] in self?.editMeter(id: id, "Grow") { try $0.growCycle() } })
            items.append(ContextMenuItem("Remove Last Cycle") { [weak self] in self?.editMeter(id: id, "Shrink") { try $0.shrinkCycle() } })
            items.append(.separator)
            items.append(ContextMenuItem("Remove Meter") { [weak self] in self?.removeMeter(id: id) })
        } else if let m = marker, m.kind == .chikari {
            let mt = m.time, track = m.layer
            items.append(ContextMenuItem("Remove Chikari") { [weak self] in self?.removeChikari(track: track, near: mt) })
        } else {
            items.append(ContextMenuItem(String(format: "Add Phrase Division at %.2f s", time)) { [weak self] in self?.insertPhraseDivision(at: time) })
            items.append(ContextMenuItem(String(format: "Add Chikari at %.2f s", time)) { [weak self] in self?.insertChikari(at: time) })
        }
        items.append(.separator)
        items.append(ContextMenuItem("Transcription Info…  (⌘I)") { [weak self] in self?.showInfo = true })
        return items
    }

    func selectTrajectory(_ id: String, extend: Bool) {
        drawSelectionPicked = editMode == .draw
        if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }

    /// Problems the loader would trip over; shown before a save.
    var validationProblems: [String] { piece?.model.map(newProblems(in:)) ?? [] }

    /// What the opened document already carried, as the web wrote it. Real pieces arrive with
    /// oddities the web lives with (a group id naming no group, say); those must not make a
    /// piece unsavable here. Only problems an edit introduced are.
    private var problemsAtOpen: Set<String> = []

    private func newProblems(in model: Piece) -> [String] {
        model.validate().filter { !problemsAtOpen.contains($0) }
    }
    /// What changed on the server since this document was opened (empty = safe to save).
    var conflictSummary: [String] = []

    /// Set when the recording could not be fetched (offline, say): the piece opens with the
    /// transcription and the synths only, and this says why.
    var mediaUnavailable: String?

    /// The recording, spectrogram and melograph for `audioID`, or nil with `mediaUnavailable`
    /// set: a transcription opens without them rather than not at all. Media fetched before is
    /// cached, so it still opens offline.
    private func fetchMediaOrNote(audioID: String) async -> MediaBundle? {
        status = "Downloading media…"
        do {
            return try await client.media(audioID: audioID) { [weak self] p in
                Task { @MainActor in self?.mediaProgress = p }
            }
        } catch {
            // Offline, or not on swara.studio any more: say so plainly, keep the transcription.
            mediaUnavailable = "Recording not available (offline, or not found on swara.studio): showing the transcription with synths only."
            return nil
        }
    }

    /// POST the current model back as the web's `updateTranscription` does, after checking
    /// that nobody else saved a newer copy in the meantime.
    /// A save is under way (one at a time: a second would see the first's newer copy on the
    /// server as a conflict).
    @ObservationIgnored private var isSaving = false

    func save(force: Bool = false) async {
        guard canSave, !isSaving, let model = piece?.model else { return }
        isSaving = true
        defer { isSaving = false }
        let problems = newProblems(in: model)
        if !problems.isEmpty {
            lastEditMessage = "Not saved: \(problems.count) problem(s) — \(problems[0])"
            return
        }
        if let url = localFileURL {
            // A local transcription saves back to its file; no server, no sign-in.
            do {
                var saved = model
                saved.dateModified = Date()
                try saved.toJSON().serializedData().write(to: url, options: .atomic)
                piece?.model?.dateModified = saved.dateModified
                loadedDateModified = saved.dateModified
                loadedModel = piece?.model
                problemsAtOpen = Set(piece?.model?.validate() ?? [])
                isDirty = false
                discardDraft()
                let warnings = saved.syllableTierWarnings()
                lastEditMessage = warnings.isEmpty ? "Saved to this Mac" : "Saved to this Mac, with warnings: \(warnings.joined(separator: "; "))"
            } catch {
                lastEditMessage = "Save failed: \(error.localizedDescription)"
            }
            return
        }
        do {
            guard let real = (client as? DemoAwareClient)?.inner as? IDTAPClient else { throw IDTAPAPIError.notSignedIn }
            if !force, let baseline = loadedDateModified {
                let serverData = try await real.transcriptionJSON(id: summary.id)
                if let serverObj = try? JSONValue.parse(serverData) {
                    let server = Piece.fromJSON(serverObj, ragaRules: loadedRules)
                    if server.dateModified > baseline {
                        conflictSummary = server.summaryOfDifferences(from: loadedModel ?? model)
                        lastEditMessage = "Someone saved a newer copy (\(conflictSummary.count) differences). Save again to overwrite."
                        loadedDateModified = nil   // the next Save proceeds
                        return
                    }
                }
            }
            let json = model.toJSON().serializedData()
            let result = try await real.updateTranscription(pieceJSON: json)
            if let obj = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
               let dm = obj["dateModified"] as? String, let d = WireDate.parse(string: dm) {
                loadedDateModified = d
            } else {
                loadedDateModified = Date()
            }
            if let d = loadedDateModified { piece?.model?.dateModified = d }
            loadedModel = piece?.model
            problemsAtOpen = Set(piece?.model?.validate() ?? [])
            isDirty = false
            conflictSummary = []
            discardDraft()
            // Syllable-tier problems never block a save in 0.3.0; say what the saved copy has.
            let warnings = piece?.model?.syllableTierWarnings() ?? []
            lastEditMessage = warnings.isEmpty ? "Saved" : "Saved, with warnings: \(warnings.joined(separator: "; "))"
        } catch IDTAPAPIError.writeGuard(let reasons, let minContract) {
            // PROP-8 write guard: the server keeps a newer client's syllable data from being
            // overwritten. Nothing is retried; the edits stay here, unsaved.
            let why = reasons.isEmpty ? "" : " (\(reasons.joined(separator: ", ")))"
            lastEditMessage = "Not saved: \(client.baseURL.host ?? "the server") refused this save because the stored copy has syllable data "
                + "this app version cannot keep\(why). It needs a client for contract \(minContract ?? "0.3.0") or later. "
                + "Your edits are still here."
        } catch {
            lastEditMessage = "Save failed: \(error)"
        }
    }

    // MARK: Phrase navigation

    /// Phrase start times from the display markers (the first phrase starts at 0).
    var phraseStarts: [Double] {
        guard let m = piece?.model, m.phraseGrid.indices.contains(editingTrack) else {
            return piece.map { p in Array(Set(p.display.markers.filter { $0.kind == .phraseDivision }.map(\.time) + [0])).sorted() } ?? []
        }
        return m.durStarts(track: editingTrack)
    }

    func goToNextPhrase() {
        let t = playheadTime
        if let next = phraseStarts.first(where: { $0 > t + 0.01 }) { seek(to: next) }
    }

    func goToPreviousPhrase() {
        let t = playheadTime
        let prev = phraseStarts.filter { $0 < t - 0.5 }.last ?? 0
        seek(to: prev)
    }

    // MARK: Loading

    func load() async {
        do {
            status = "Fetching transcription…"
            let json = try await client.transcriptionJSON(id: summary.id)
            var rules: Data? = nil
            if let raga = summary.ragaName {
                rules = try? await client.ragaRulesJSON(name: raga)
            }
            status = "Decoding…"
            let loaded = try pieces.load(json: json, ragaRules: rules)
            piece = loaded
            loadedDateModified = loaded.model?.dateModified
            loadedModel = loaded.model
            problemsAtOpen = Set(loaded.model?.validate() ?? [])
            loadedRules = rules.flatMap { try? JSONValue.parse($0) }
            viewport = Viewport(timeStart: 0, timeEnd: min(LoadedPiece.openingSeconds, max(5, loaded.duration)),
                                logFreqMin: loaded.initialLogFreqRange.lowerBound,
                                logFreqMax: loaded.initialLogFreqRange.upperBound)
            tuningGains = Array(repeating: 0, count: loaded.score.tuningTones.count)
            for t in loaded.tracks {
                trackGains[t.id] = 1
                secondStringGains[t.id] = 1
                chikariGains[t.id] = 1
            }

            status = "Starting audio…"
            let engine = try AudioEngine()
            engine.load(score: loaded.score)
            engine.setMasterGain(masterGain)
            self.engine = engine

            if let audioID = summary.audioID,
               let media = await fetchMediaOrNote(audioID: audioID) {
                status = "Loading spectrogram…"
                let fileDuration = MediaLoaders.recordingDuration(of: media.audioURL) ?? loaded.duration
                let excerpt = loaded.excerpt
                transcribableRecording = excerpt == nil ? media.audioURL : nil   // an excerpt's times aren't the file's
                let specDuration = excerpt.map { $0.end - $0.start } ?? fileDuration
                async let spec = MediaLoaders.spectrogram(from: media, duration: fileDuration)
                async let melo = MediaLoaders.melograph(from: media)
                if var sp = try? await spec {
                    if let ex = excerpt { sp = MediaLoaders.crop(sp, start: ex.start, end: ex.end, total: fileDuration) }
                    spectrogram = sp
                }
                if var me = try? await melo {
                    if let ex = excerpt { me = MediaLoaders.crop(me, start: ex.start, end: ex.end) }
                    melograph = me
                }
                status = "Opening recording…"
                do {
                    try await engine.loadRecording(url: media.audioURL,
                                                   offsetSeconds: excerpt?.start ?? 0,
                                                   lengthSeconds: excerpt.map { $0.end - $0.start })
                    setMatchFile(media.audioURL, offset: excerpt?.start ?? 0, length: excerpt.map { $0.end - $0.start })
                    if specDuration > loaded.duration { piece?.duration = specDuration }
                    if let d = engine.recordingDuration, d > (piece?.duration ?? 0) { piece?.duration = d }
                } catch {
                    status = "Recording unavailable (\(error)); synths only."
                }
            } else if let file = localFileURL, let rec = LocalLibrary.recordingURL(for: file) {
                // A transcription on this Mac plays the recording kept beside it.
                status = "Opening recording…"
                do {
                    try await engine.loadRecording(url: rec)
                    recordingFileName = rec.lastPathComponent
                    transcribableRecording = rec
                    localRecordingToAnalyse = rec
                    loadRecordingVoice(for: rec)
                    setMatchFile(rec)
                    if let d = engine.recordingDuration, d > (piece?.duration ?? 0) { piece?.duration = d }
                } catch {
                    mediaUnavailable = "The recording “\(rec.lastPathComponent)” could not be opened; synths only."
                }
            }
            try engine.startOutput()
            isReady = true
            status = mediaUnavailable ?? "Ready"
            startTimer()
            if let rec = localRecordingToAnalyse { Task { await loadLocalMedia(for: rec) } }
        } catch {
            loadError = "Could not open “\(summary.title)”: \(error.localizedDescription)"
        }
    }

    /// The file name of the recording a transcription on this Mac plays, if it has one.
    var recordingFileName: String?
    /// The whole recording this transcription plays, on this Mac, for the model to transcribe
    /// into a new track (#17). Nil without a recording, or for an excerpt of one.
    var transcribableRecording: URL?
    @ObservationIgnored private var localRecordingToAnalyse: URL?

    // MARK: Voice (Klatt voice preset): singer, location, or the recording alone

    /// The singer of this transcription (its `soloist`). Transcriptions on this Mac with the same
    /// singer share open phase and bandwidth, the voice fields, made from all their recordings.
    var singer: String { piece?.model?.soloist?.trimmingCharacters(in: .whitespaces) ?? "" }
    /// Where this transcription's recording was made (room, mic, source): the file's own
    /// `location` (#18), else the label this Mac keeps for the recording. Recordings of the
    /// singer at the same location share tilt and tract scale, which follow the recording chain
    /// rather than the singer (atsl TWO_PASS.md §5).
    var location: String {
        LocalLibrary.location(file: piece?.model?.location, recordingLabel: recordingLocation.isEmpty ? nil : recordingLocation)
    }
    /// This Mac's location label for the recording (from before locations were kept in files).
    private(set) var recordingLocation = ""

    /// Where the voice playing now came from.
    enum VoiceSource: Equatable { case none, recording, pooled(singer: String, location: String) }
    private(set) var voiceSource: VoiceSource = .none
    /// The voice for this transcription, or nil (IDTAP's default voice).
    private(set) var recordingVoice: VocalVoice?
    /// Play the vocal tracks in that voice, or in IDTAP's default voice (for comparing).
    var useRecordingVoice = true { didSet { applyVoice() } }
    @ObservationIgnored private var voiceRecording: URL?
    #if os(macOS)
    let voiceMaker = VoicePresetMaker()
    #endif

    /// The vocal tracks get the voice or the default one.
    func applyVoice() {
        guard let engine, let tracks = piece?.score.tracks else { return }
        appliedVoices = [:]
        for (i, t) in tracks.enumerated() where t.instrument == .vocalMale || t.instrument == .vocalFemale {
            // a track's own constants (Formants panel) come before the preset
            let v = voice(forTrack: i)
            engine.setVoice(track: i, v)
            appliedVoices[i] = v
        }
        measureVoiceLevel()
    }

    private func loadRecordingVoice(for rec: URL) {
        voiceRecording = rec
        recordingLocation = LocalLibrary.location(ofRecording: rec) ?? ""
        reloadVoice()
    }

    /// Open phase and bandwidth from the singer's pooled voice; tilt and tract scale from the
    /// singer's voice at this location (or everyone's there, without a singer). A missing part
    /// falls back to the other pooled voice; with neither, the recording's own voice.
    func reloadVoice() {
        let read: (URL) -> VocalVoice? = { url in (try? Data(contentsOf: url)).flatMap { try? VocalVoice.fromPreset($0) } }
        let singerV = singer.isEmpty ? nil : read(LocalLibrary.singerVoiceURL(singer))
        let placeV = location.isEmpty ? nil : read(LocalLibrary.locationVoiceURL(singer: singer, location: location))
        if let base = singerV ?? placeV {
            let chain = placeV ?? base
            recordingVoice = VocalVoice(openPhase: base.openPhase, tiltDb: chain.tiltDb,
                                        tractScale: chain.tractScale, bandwidthScale: base.bandwidthScale)
            voiceSource = .pooled(singer: singerV == nil ? "" : singer, location: placeV == nil ? "" : location)
        } else if let rec = voiceRecording, let v = read(LocalLibrary.voicePresetURL(for: rec)) {
            recordingVoice = v; voiceSource = .recording
        } else {
            recordingVoice = nil; voiceSource = .none
        }
        applyVoice()
    }

    /// Label this transcription with its singer (an undoable edit; ⌘S saves it).
    func setSinger(_ name: String) { setInfo(singer: name) }

    /// Label where the recording was made: the file's `location` (an undoable edit; ⌘S saves
    /// it), and this Mac's label for the recording, which voice pooling also reads.
    func setLocation(_ name: String) { setInfo(location: name) }

    /// Transcription Info (#18): title, singer and location as one undoable edit. nil leaves
    /// a field as it is.
    func setInfo(title: String? = nil, singer newSinger: String? = nil, location newLocation: String? = nil) {
        let clean = { (s: String?) in s?.trimmingCharacters(in: .whitespaces) }
        let t = clean(title).flatMap { $0.isEmpty || $0 == displayTitle ? nil : $0 }
        let s = clean(newSinger).flatMap { $0 == singer ? nil : $0 }
        let l = clean(newLocation).flatMap { $0 == location ? nil : $0 }
        guard t != nil || s != nil || l != nil else { return }
        let label = [t.map { _ in "Title" }, s.map { _ in "Singer" }, l.map { _ in "Location" }].compactMap { $0 }
        applyEdit(label.count == 1 ? label[0] : "Transcription info") { m in
            if let t { m.title = t }
            if let s { m.soloist = s.isEmpty ? nil : s }
            if let l { m.location = l }
        }
        // "Santa Cruz" typed on purpose reads as the web's default in the file; this Mac's label
        // for the recording keeps it from falling back to an older one.
        if let l, l == LocalLibrary.webDefaultLocation, let rec = voiceRecording {
            LocalLibrary.setLocation(l, ofRecording: rec)
            recordingLocation = l
        }
        if s != nil || l != nil { reloadVoice() }
    }

    /// The window's title: the transcription's own title, else the library's.
    var displayTitle: String {
        let t = piece?.model?.title.trimmingCharacters(in: .whitespaces) ?? ""
        return t.isEmpty || t.lowercased() == "untitled" ? summary.title : t
    }

    /// Under the window title: raga · singer · location, and the owner when it isn't you.
    func subtitle(currentUserID: String?) -> String {
        var parts = [piece?.model?.raga.name ?? summary.ragaName ?? "", singer, location]
        if let owner = summary.ownerName, let uid = summary.userID, uid != currentUserID { parts.append(owner) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    #if os(macOS)
    private func withThis(_ recs: [URL]) -> [URL] {
        var out = recs
        if let rec = voiceRecording, !out.contains(where: { $0.standardizedFileURL == rec.standardizedFileURL }) { out.append(rec) }
        return out
    }
    /// The recordings the singer's voice is made from: every saved transcription labelled with
    /// this singer, plus this one (whose label may not be saved yet).
    var voiceRecordings: [URL] { singer.isEmpty ? withThis([]) : withThis(LocalLibrary.recordings(ofSinger: singer)) }
    /// The recordings the location's voice is made from (this singer's, at this location).
    var locationRecordings: [URL] {
        location.isEmpty ? [] : withThis(LocalLibrary.recordings(atLocation: location, singer: singer.isEmpty ? nil : singer))
    }

    /// Make the voice (two-pass Klatt predictor, pass 1, after hum removal). With a singer: their
    /// voice from all their recordings; with a location: the singer's voice there, from their
    /// recordings at that location (one run when both would use the same recordings). With
    /// neither: this recording's own voice.
    func makeRecordingVoice() async {
        guard let thisRec = voiceRecording else {
            lastEditMessage = "A voice is made from the recordings of transcriptions on this Mac."
            return
        }
        var notes: [String] = []
        func run(_ recs: [URL], name: String, out: URL) async -> Bool {
            voiceMaker.start(recordings: recs, name: name, out: out)
            while voiceMaker.isRunning { try? await Task.sleep(for: .milliseconds(150)) }
            if isClosed { return false }
            if case .failed(let msg) = voiceMaker.state { lastEditMessage = msg; return false }
            notes.append("\(name): \(recs.count) recording\(recs.count == 1 ? "" : "s"), \(voiceMaker.chunks) stretches"
                         + (voiceMaker.tooLittleSinging ? " (under ~2 min of singing: rough)" : ""))
            return true
        }
        if singer.isEmpty && location.isEmpty {
            guard await run([thisRec], name: summary.title, out: LocalLibrary.voicePresetURL(for: thisRec)) else { return }
        } else {
            let singerRecs = voiceRecordings, placeRecs = locationRecordings
            if !singer.isEmpty {
                guard await run(singerRecs, name: singer, out: LocalLibrary.singerVoiceURL(singer)) else { return }
            }
            if !location.isEmpty {
                let out = LocalLibrary.locationVoiceURL(singer: singer, location: location)
                let same = Set(placeRecs.map(\.standardizedFileURL)) == Set(singerRecs.map(\.standardizedFileURL)) && !singer.isEmpty
                if same {
                    try? FileManager.default.removeItem(at: out)
                    try? FileManager.default.copyItem(at: LocalLibrary.singerVoiceURL(singer), to: out)
                    notes.append("\(location): the same recordings")
                } else {
                    let name = singer.isEmpty ? location : "\(singer) @ \(location)"
                    guard await run(placeRecs, name: name, out: out) else { return }
                }
            }
        }
        useRecordingVoice = true
        reloadVoice()
        if let v = recordingVoice {
            lastEditMessage = String(format: "Voice: open phase %.2f, tilt %.1f dB, tract ×%.2f, bandwidth ×%.2f. ", v.openPhase, v.tiltDb, v.tractScale, v.bandwidthScale)
                + notes.joined(separator: "; ")
        }
    }
    #endif
    /// The spectrogram and melograph of a recording on this Mac are being made.
    private(set) var isAnalysingRecording = false

    /// Spectrogram and melograph for a recording on this Mac: from the cache, or made in the
    /// background (swara.studio makes them only for its own recordings; see LocalMedia).
    func loadLocalMedia(for rec: URL) async {
        if let c = LocalMedia.cached(for: rec) {
            spectrogram = c.spectrogram
            melograph = c.melograph
            return
        }
        isAnalysingRecording = true
        lastEditMessage = "Making the spectrogram and pitch trace of the recording…"
        defer { isAnalysingRecording = false }
        do {
            let r = try await LocalMedia.analyse(rec)
            guard recordingFileName == rec.lastPathComponent else { return }      // replaced meanwhile
            spectrogram = r.spectrogram
            melograph = r.melograph
            lastEditMessage = "Spectrogram and pitch trace made on this Mac"
        } catch {
            lastEditMessage = "No spectrogram for the recording: \(error.localizedDescription)"
        }
    }

    /// Add the recording of a transcription on this Mac that has none: the audio file is copied
    /// in beside it, plays at once, and the transcription grows to the recording's length if it
    /// is shorter (an undoable edit; ⌘S saves it). A recording once attached is not replaced.
    func addRecording(from audio: URL) async {
        guard let file = localFileURL else {
            lastEditMessage = "Recordings can be added to transcriptions on this Mac."
            return
        }
        guard recordingFileName == nil else {
            lastEditMessage = "This transcription already has its recording; it can't be replaced."
            return
        }
        do {
            // Only reached with no playable recording: one in the index that failed to load
            // is replaced (copy first, then the old one to the Trash). The copy runs off the main
            // thread: a long WAV is a few hundred MB.
            lastEditMessage = "Copying the recording…"
            let copy = try await Task.detached(priority: .userInitiated) {
                try LocalLibrary.attachRecording(audio, toFile: file, replacingUnplayable: true)
            }.value
            guard !isClosed else { return }
            guard let engine else { return }
            try await engine.loadRecording(url: copy)
            recordingFileName = copy.lastPathComponent
            transcribableRecording = copy
            spectrogram = nil
            melograph = nil
            Task { await loadLocalMedia(for: copy) }
            loadRecordingVoice(for: copy)
            setMatchFile(copy)
            if let d = engine.recordingDuration {
                if (piece?.model?.durTot ?? 0) < d - 1e-3 {
                    applyEdit("Fit to recording") { $0.extend(toDuration: d) }
                }
                if d > (piece?.duration ?? 0) { piece?.duration = d }
            }
            lastEditMessage = "Recording added: \(copy.lastPathComponent)"
        } catch {
            lastEditMessage = "Could not add the recording: \(error.localizedDescription)"
        }
    }

    /// Attach a local audio file as the recording (demo/testing path; the normal path goes
    /// through the media cache in `load()`).
    var recordingDuration: Double? { engine?.recordingDuration }
    /// Engine musical time read directly (not the block-quantised `playheadTime`).
    var engineTime: Double { engine?.musicalTime ?? 0 }
    /// The mixer's meters: each track's and the recording's peak since the last call (after
    /// their faders, before the output), and the output's last block.
    func takeMeterPeaks() -> (tracks: [Float], recording: Float, output: Float) {
        guard let engine else { return ([], 0, 0) }
        let n = (piece?.tracks.map(\.id).max() ?? -1) + 1
        let p = engine.takePeaks(trackCount: n)
        return (p.tracks, p.recording, engine.peakLevel)
    }
    var hasRecording: Bool { engine?.recordingDuration != nil }
    func attachRecording(url: URL) async throws {
        guard let engine else { throw AudioEngineError.notImplemented("engine not started") }
        try await engine.loadRecording(url: url)
        setMatchFile(url)
    }

    /// Set by close(): a voice still being made when the piece closed is not applied to it.
    @ObservationIgnored private(set) var isClosed = false

    func close() {
        isClosed = true
        matchTask?.cancel()
        #if os(macOS)
        voiceMaker.cancel()
        #endif
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        if let playObserver { NotificationCenter.default.removeObserver(playObserver); self.playObserver = nil }
        timer?.invalidate()
        timer = nil
        engine?.pause()
        engine?.stopOutput()
        engine = nil
    }

    // MARK: Transport

    @ObservationIgnored private var playStartTime: Double = 0
    func togglePlay() {
        guard let engine else { return }
        if engine.isPlaying {
            engine.pause()
            if playheadReturn { engine.seek(to: playStartTime); playheadTime = playStartTime }
        } else {
            NotificationCenter.default.post(name: Self.willPlay, object: self)
            // With a loop on, play starts at the loop's start, unless the playhead is already
            // inside the loop (paused part-way through it), where it carries on.
            if let r = loopRegion, !(playheadTime >= r.0 && playheadTime < r.1 - 1e-3) {
                engine.seek(to: r.0)
                playheadTime = r.0
            }
            pushLoop(force: true)
            playStartTime = engine.musicalTime
            engine.play()
        }
        isPlaying = engine.isPlaying
        tick()
    }

    func seek(to t: Double) {
        guard let engine, let piece else { return }
        let clamped = min(max(0, t), piece.duration)
        engine.seek(to: clamped)
        playheadTime = clamped
        // Only bring an off-screen playhead into view: a click on the plot must not move the
        // picture out from under the pointer.
        if followPlayhead, clamped < viewport.timeStart || clamped > viewport.timeEnd { ensureVisible(clamped) }
    }

    func nudge(by seconds: Double) { seek(to: playheadTime + seconds) }

    /// True while a loop made or changed during playback waits for the next Play.
    private(set) var loopPending = false

    /// Hands the loop to the engine. A loop made or changed while playing waits for the next
    /// Play, so it never pulls the playhead away mid-listen; switching the loop off takes
    /// effect at once.
    private func pushLoop(force: Bool = false) {
        let on = loopEnabled && loopEnd > loopStart
        if !force, on, engine?.isPlaying == true {
            if !loopPending { loopPending = true }
            return
        }
        if loopPending { loopPending = false }
        engine?.setLoop(enabled: on, start: loopStart, end: loopEnd)
    }

    func setTrackGain(_ track: Int, _ g: Float) { trackGains[track] = g; pushTrackGains(track) }
    func setSecondStringGain(_ track: Int, _ g: Float) { secondStringGains[track] = g; pushTrackGains(track) }
    func setChikariGain(_ track: Int, _ g: Float) { chikariGains[track] = g; pushTrackGains(track) }
    func setTrackPan(_ track: Int, _ p: Float) { trackPans[track] = p; engine?.setTrackPan(track: track, p) }
    /// Whether any channel is soloed, and so whether an unsoloed one is silent.
    var anySolo: Bool { !soloTracks.isEmpty || recordingSoloed }
    func trackIsHeard(_ track: Int) -> Bool { !mutedTracks.contains(track) && (!anySolo || soloTracks.contains(track)) }
    var recordingIsHeard: Bool { !recordingMuted && (!anySolo || recordingSoloed) }
    /// Every channel's gain to the engine, after mute and solo.
    private func pushMix() {
        for t in trackGains.keys { pushTrackGains(t) }
        if let matchTrack, trackGains[matchTrack] == nil { pushTrackGains(matchTrack) }
        let trim = matchVoiceLevel ? vocalMatch?.recordingGain ?? 1 : 1
        engine?.setRecordingGain(recordingIsHeard ? recordingGain * trim : 0)
    }
    private func pushTrackGains(_ track: Int) {
        let mute: Float = trackIsHeard(track) ? 1 : 0
        let trim = matchVoiceLevel && track == matchTrack ? vocalMatch?.voiceGain ?? 1 : 1
        engine?.setTrackGain(track: track, string: 0, gain: (trackGains[track] ?? 1) * mute * trim)
        engine?.setTrackGain(track: track, string: 1, gain: (secondStringGains[track] ?? 1) * mute)
        engine?.setChikariGain(track: track, gain: (chikariGains[track] ?? 1) * mute)
    }
    func setTuningGain(_ degree: Int, _ g: Float) {
        guard degree < tuningGains.count else { return }
        tuningGains[degree] = g
        engine?.setTuningGain(degree: degree, gain: g)
    }
    func audition(track: Int, frequency: Double) {
        guard let inst = piece?.tracks.first(where: { $0.id == track })?.instrument else { return }
        engine?.audition(instrument: inst, frequency: frequency)
    }

    // MARK: Playhead timer (coarse; block mode updates once per second)

    private func startTimer() {
        timer?.invalidate()
        let interval: TimeInterval = playheadStyle == .block ? 0.25 : 0.1
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func restartTimerForStyle() { startTimer() }

    private func tick() {
        guard let engine else { return }
        if !engine.isPlaying, let pendingMatch {
            vocalMatch = pendingMatch.match
            self.pendingMatch = nil
            pushMix()
        }
        if isPlaying != engine.isPlaying { isPlaying = engine.isPlaying }
        let t = engine.musicalTime
        // The web's source node ends at the end of the recording and the player pauses and
        // returns to the start (EditorAudioPlayer.vue `ended`); the engine itself never stops.
        if isPlaying, loopRegion == nil, let piece, t >= piece.duration - 1e-6 {
            engine.pause()
            engine.seek(to: 0)
            isPlaying = false
            playheadTime = 0
            return
        }
        // Block mode: only publish on the second boundary so nothing re-draws in between.
        // Publish only real changes: every assignment re-renders whatever reads the playhead,
        // and this timer runs while paused too.
        if playheadStyle == .block {
            if floor(t) != floor(playheadTime) || (!isPlaying && t != playheadTime) { playheadTime = t }
        } else if t != playheadTime {
            playheadTime = t
        }
        if isPlaying, followPlayhead, t > viewport.timeEnd || t < viewport.timeStart {
            ensureVisible(t)
        }
    }

    // MARK: Viewport (quantised)

    /// Web horizontalMoveGraph: shift the view by `fraction` of its width (0.1 per arrow, 0.5 per bracket).
    func scrollView(byFraction fraction: Double) {
        guard let piece else { return }
        let span = viewport.timeSpan
        var start = viewport.timeStart + fraction * span
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    func zoom(by factor: Double) {
        guard let piece else { return }
        let anchor = min(max(playheadTime, viewport.timeStart), viewport.timeEnd)
        var span = viewport.timeSpan / factor
        span = min(max(2, span), max(2, piece.duration))
        let frac = (anchor - viewport.timeStart) / max(viewport.timeSpan, 1e-9)
        var start = anchor - frac * span
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    /// The editor bar's zoom sliders: show `span` seconds (anchored like `zoom(by:)`) or
    /// `span` octaves (about the middle), within the same limits.
    var timeSpanLimits: ClosedRange<Double> { 2...max(2.01, pieceInfo.duration ?? 30) }
    static let pitchSpanLimits: ClosedRange<Double> = 0.5...6
    func setTimeSpan(_ span: Double) {
        let s = min(max(span, timeSpanLimits.lowerBound), timeSpanLimits.upperBound)
        guard abs(s - viewport.timeSpan) > 1e-6 else { return }
        zoom(by: viewport.timeSpan / s)
    }
    func setPitchSpan(_ span: Double) {
        let s = min(max(span, Self.pitchSpanLimits.lowerBound), Self.pitchSpanLimits.upperBound)
        guard abs(s - viewport.logFreqSpan) > 1e-6 else { return }
        zoomVertical(by: viewport.logFreqSpan / s)
    }

    func zoomVertical(by factor: Double) {
        let span = viewport.logFreqSpan / factor
        let clamped = min(max(0.5, span), 6)
        let mid = (viewport.logFreqMin + viewport.logFreqMax) / 2
        viewport.logFreqMin = mid - clamped / 2
        viewport.logFreqMax = mid + clamped / 2
    }

    /// The editor bar's fit buttons (Logic's |↔| and ↕), one jump each. Time: the selection's
    /// span with a little room either side, or the whole piece when nothing is selected.
    func fitTime() {
        guard let piece else { return }
        let sel = piece.display.trajectories.filter { selection.contains($0.id) }
        var lo = 0.0, hi = piece.duration
        if let first = sel.compactMap({ $0.points.first?.t }).min(), let last = sel.compactMap({ $0.points.last?.t }).max() {
            let pad = max((last - first) * 0.05, 0.25)
            lo = first - pad; hi = last + pad
        }
        let span = min(max(hi - lo, timeSpanLimits.lowerBound), max(piece.duration, timeSpanLimits.lowerBound))
        let start = min(max(0, (lo + hi) / 2 - span / 2), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    /// Pitch: the selected trajectories' range, or every sounding trajectory in view, with a
    /// fifth of an octave of room above and below; within the pitch zoom limits.
    func fitPitch() {
        guard let piece else { return }
        let trajs = piece.display.trajectories.filter { !$0.isSilent }
        let chosen = selection.isEmpty
            ? trajs.filter { t in t.points.contains { $0.t >= viewport.timeStart && $0.t <= viewport.timeEnd } }
            : trajs.filter { selection.contains($0.id) }
        let inView = selection.isEmpty, t0 = viewport.timeStart, t1 = viewport.timeEnd
        let lfs = chosen.flatMap { t in t.points.filter { !inView || ($0.t >= t0 && $0.t <= t1) }.map(\.lf) }
        guard let lo = lfs.min(), let hi = lfs.max() else { return }
        let pad = 0.2
        let span = min(max(hi - lo + 2 * pad, Self.pitchSpanLimits.lowerBound), Self.pitchSpanLimits.upperBound)
        let mid = (lo + hi) / 2
        viewport.logFreqMin = mid - span / 2
        viewport.logFreqMax = mid + span / 2
    }

    /// Shift the view by `fraction` of its height (the side buttons use half a view).
    func stepScrollVertical(_ fraction: Double) {
        let span = viewport.logFreqSpan
        viewport.logFreqMin += fraction * span
        viewport.logFreqMax += fraction * span
    }

    /// Overview strip click: put `t` in the middle of the view (one jump).
    func centerViewport(on t: Double) {
        guard let piece else { return }
        let span = viewport.timeSpan
        var start = t - span / 2
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    private func ensureVisible(_ t: Double) {
        guard let piece else { return }
        let span = viewport.timeSpan
        // Jump so the playhead lands 15 % in from the left edge, like horizontalMoveGraph(0.85).
        var start = t - span * 0.15
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }
}
