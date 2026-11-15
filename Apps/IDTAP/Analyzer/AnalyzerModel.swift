#if os(macOS)
import SwiftUI
import IDTAPCore
import AppKit

/// The Analyzer window (#20): one per app, following the transcription in the editor window
/// that was in front last. Query Display first; the other analysis types come later.
@MainActor @Observable
final class AnalyzerModel {
    /// The analysis types of the web's Analyzer, in its order. Only Query is built so far.
    enum Kind: String, CaseIterable, Identifiable {
        case query = "Query", prevalence = "Pitch Prevalence", patterns = "Pitch Patterns"
        case assemblages = "Assemblages", datasets = "Datasets"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .query: return "magnifyingglass"
            case .prevalence: return "chart.bar.xaxis"
            case .patterns: return "point.3.connected.trianglepath.dotted"
            case .assemblages: return "square.grid.3x2"
            case .datasets: return "tablecells"
            }
        }
        var isBuilt: Bool { self == .query }
    }

    static let shared = AnalyzerModel()

    var kind: Kind = .query
    /// The editor window whose transcription is analysed.
    private(set) weak var target: WindowModel?
    var spec = QuerySetSpec()
    var track = 0
    var commonPitchRange = true
    private(set) var answers: [QueryAnswer] = []
    /// What the last search asked, so the results header stays true after the controls change.
    private(set) var answeredSummary: String?
    private(set) var message: String?
    private(set) var saved: [SavedQuery] = []
    /// The match last clicked (highlighted in the grid).
    var chosen: Int?

    let store = SavedQueryStore(url: LocalLibrary.folder.appendingPathComponent(".analyzer-queries.json"))
    @ObservationIgnored private var keyObserver: NSObjectProtocol?

    private init() {
        saved = store.load()
        #if os(macOS)
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let nsWindow = note.object as? NSWindow
            MainActor.assumeIsolated { self?.windowBecameKey(nsWindow) }
        }
        #endif
    }

    // MARK: Which transcription

    var document: DocumentSession? { target?.document }
    var piece: Piece? { document?.piece?.model }

    /// An editor window coming to the front becomes the one analysed; the Analyzer's own
    /// window (or a library) leaves it as it was.
    func windowBecameKey(_ nsWindow: NSWindow?) {
        guard let nsWindow, let app = appModel,
              let w = app.windows.first(where: { $0.nsWindow === nsWindow }), w.document != nil else { return }
        follow(w)
    }

    /// The app model, set when the window first appears.
    @ObservationIgnored weak var appModel: AppModel?

    func attach(app: AppModel, front: WindowModel?) {
        appModel = app
        if let front, front.document != nil { follow(front) }
        else if target?.document == nil, let w = app.windows.last(where: { $0.document != nil }) { follow(w) }
    }

    func follow(_ window: WindowModel) {
        guard window !== target else { return }
        let changed = window.document?.summary.id != target?.document?.summary.id
        target = window
        if changed {
            answers = []; answeredSummary = nil; message = nil; chosen = nil
            track = min(window.document?.editingTrack ?? 0, max(0, trackCount - 1))
        }
    }

    var trackCount: Int { piece?.phraseGrid.count ?? 0 }
    var vocal: Bool {
        guard let p = piece, p.instrumentation.indices.contains(track) else { return false }
        return p.instrumentation[track].isVocal
    }

    /// The categories the current segmentation allows.
    var categories: [QueryCategory] { QueryRowSpec.categories(for: spec.segmentation, vocal: vocal) }

    /// The piece's pitches over three octaves around Sa, for the pitch menus (high to low, as
    /// the web lists them).
    var pitchChoices: [QueryPitch] {
        guard let raga = piece?.raga else { return [] }
        return raga.getPitches(low: raga.fundamental / 2.05, high: raga.fundamental * 4.1)
            .map(QueryPitch.init).reversed()
    }

    func pitchName(_ p: QueryPitch) -> String {
        guard let raga = piece?.raga else { return "" }
        return p.pitch(in: raga).octavedSargamLetter
    }

    // MARK: Search

    func run() {
        guard let piece else { message = "Open a transcription to search it."; return }
        spec = spec.normalized(vocal: vocal)
        do {
            answers = try spec.run(piece: piece, track: min(track, max(0, trackCount - 1)))
            message = answers.isEmpty ? "No matches." : "\(answers.count) match\(answers.count == 1 ? "" : "es")"
        } catch {
            answers = []
            message = "\(error)"
        }
        answeredSummary = describe(spec, raga: piece.raga)
        chosen = nil
    }

    func describe(_ s: QuerySetSpec, raga: Raga) -> String {
        let parts = s.rows.map { "\(Self.categoryName($0.category)) \($0.summary(raga: raga))" }
        return parts.joined(separator: s.every ? "  and  " : "  or  ")
    }

    /// Moves the editor to a match: the playhead to its start, the view around it, and its
    /// trajectories selected; the editor window comes forward.
    func reveal(_ index: Int, bringForward: Bool = true) {
        guard answers.indices.contains(index), let doc = document else { return }
        chosen = index
        doc.reveal(answers[index], track: track)
        #if os(macOS)
        if bringForward { target?.nsWindow?.makeKeyAndOrderFront(nil) }
        #endif
    }

    func loop(_ index: Int) {
        guard answers.indices.contains(index), let doc = document else { return }
        let a = answers[index]
        doc.loopStart = a.startTime; doc.loopEnd = a.endTime; doc.loopEnabled = true
        reveal(index)
    }

    // MARK: Rows

    func addRow() { spec.rows.append(QueryRowSpec()); spec = spec.normalized(vocal: vocal) }
    func removeRow(_ i: Int) { if spec.rows.count > 1, spec.rows.indices.contains(i) { spec.rows.remove(at: i) } }

    // MARK: Saved queries

    func save(name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        do { saved = try store.save(name: n, spec: spec.normalized(vocal: vocal)); message = "Saved “\(n)”." }
        catch { message = "Couldn't save: \(error.localizedDescription)" }
    }

    func load(_ q: SavedQuery) {
        spec = q.spec.normalized(vocal: vocal)
        run()
    }

    func deleteSaved(_ q: SavedQuery) {
        do { saved = try store.delete(id: q.id) } catch { message = "Couldn't delete: \(error.localizedDescription)" }
    }

    // MARK: Export

    /// Writes results.csv and one PNG per match into `folder`; returns the files written.
    @discardableResult
    func export(to folder: URL) throws -> [URL] {
        guard let piece else { return [] }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [URL] = []
        let csv = folder.appendingPathComponent("results.csv")
        try QueryResultsCSV.make(answers, piece: piece).write(to: csv, atomically: true, encoding: .utf8)
        out.append(csv)
        let range = commonPitchRange ? MatchGeometry.commonRange(answers) : nil
        for (i, a) in answers.enumerated() {
            #if os(macOS)
            guard let png = MatchThumbnail.png(answer: a, piece: piece, track: track, range: range) else { continue }
            let url = folder.appendingPathComponent(String(format: "match-%03d.png", i + 1))
            try png.write(to: url)
            out.append(url)
            #endif
        }
        return out
    }

    // MARK: Names

    static func categoryName(_ c: QueryCategory) -> String {
        switch c {
        case .pitch: return "Pitch"
        case .pitchSequenceStrict: return "Pitch Sequence (strict)"
        case .pitchSequenceLoose: return "Pitch Sequence (loose)"
        case .trajectoryID: return "Trajectory"
        case .trajSequenceStrict: return "Trajectory Sequence (strict)"
        case .trajSequenceLoose: return "Trajectory Sequence (loose)"
        case .sectionTopLevel: return "Section Type"
        case .alapSection: return "Alap Section"
        case .compType: return "Composition Type"
        case .compSecTempo: return "Comp.-section/Tempo"
        case .tala: return "Tala"
        case .phraseType: return "Phrase Type"
        case .elaborationType: return "Elaboration"
        case .vocalArtType, .instArtType: return "Articulation"
        case .incidental: return "Incidental"
        case .vowel: return "Vowel"
        case .startingConsonant: return "Starting Consonant"
        case .endingConsonant: return "Ending Consonant"
        case .anyConsonant: return "Consonant"
        }
    }

    static func segmentationName(_ s: QuerySegmentation) -> String {
        switch s {
        case .phrase: return "Phrase"
        case .group: return "Group"
        case .sequenceOfTrajectories: return "Trajectory Sequence"
        case .connectedSequenceOfTrajectories: return "Connected Trajectories"
        }
    }

    static func designatorName(_ d: QueryDesignator) -> String {
        switch d {
        case .includes: return "includes"
        case .excludes: return "excludes"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        }
    }
}

extension DocumentSession {
    /// The Analyzer's Go (#20): the playhead to the match's start, the view around the match
    /// (zooming out if it doesn't fit), and its sounding trajectories selected.
    func reveal(_ a: QueryAnswer, track: Int) {
        guard let piece else { return }
        if editingTrack != track, track < (piece.model?.phraseGrid.count ?? 0) { editingTrack = track }
        let span = max(viewport.timeSpan, min(piece.duration, a.duration * 1.3))
        var start = a.startTime - (span - a.duration) / 2
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
        selection = Set(a.trajectories.filter { $0.id != 12 }.map(\.uniqueId))
        seek(to: a.startTime)
    }
}
#endif
