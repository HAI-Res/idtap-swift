import Foundation
import IDTAPCore

/// Several transcriptions in one file, as tracks (#17): an empty track to transcribe by hand,
/// or the model's transcription of this piece's recording. Both are one undoable edit.
extension DocumentSession {
    /// Tracks are drawn and played with the voice of their instrument; a new hand track takes
    /// track 1's, a model track the vocal of track 1's voice (male unless it is Vocal (F)).
    var firstInstrument: Instrument { piece?.model?.instrumentation.first ?? .vocalM }
    var modelTrackInstrument: Instrument { firstInstrument == .vocalF ? .vocalF : .vocalM }

    /// Edit Transcription ▸ Add Empty Track: switches to it.
    func addEmptyTrack(title: String) {
        var index: Int?
        applyEdit("Add track") { index = $0.addTrack(instrument: firstInstrument, title: title) }
        if let index { editingTrack = index }
    }

    /// Track ▸ Rename Track…
    func renameTrack(_ track: Int, title: String) {
        guard let m = piece?.model, m.instrumentation.indices.contains(track),
              (m.trackTitles.indices.contains(track) ? m.trackTitles[track] : "") != title.trimmingCharacters(in: .whitespaces) else { return }
        applyEdit("Rename track") { $0.renameTrack(track, title: title) }
    }

    /// Track ▸ Delete Track…: one undoable edit. The tracks after it move up one, and so do
    /// their Show/Sonify and gain settings; the picker stays on the same track where it can.
    func deleteTrack(_ track: Int) {
        guard let m = piece?.model, m.instrumentation.count > 1, m.instrumentation.indices.contains(track) else { return }
        let shift: (Int) -> Int? = { $0 == track ? nil : ($0 > track ? $0 - 1 : $0) }
        let editing = editingTrack       // applyEdit clamps it to the shorter list first
        applyEdit("Delete track") { try $0.removeTrack(track) }
        guard piece?.model?.instrumentation.count == m.instrumentation.count - 1 else { return }
        hiddenTracks = Set(hiddenTracks.compactMap(shift))
        mutedTracks = Set(mutedTracks.compactMap(shift))
        soloTracks = Set(soloTracks.compactMap(shift))
        trackPans = Dictionary(uniqueKeysWithValues: trackPans.compactMap { k, v in shift(k).map { ($0, v) } })
        for (t, p) in trackPans { setTrackPan(t, p) }
        trackGains = Dictionary(uniqueKeysWithValues: trackGains.compactMap { k, v in shift(k).map { ($0, v) } })
        editingTrack = shift(editing) ?? max(0, track - 1)
    }

    /// The editing track's shapes in tile order (the inspector's grid, the bar's palette).
    var editingTrackShapes: [Int] {
        barShapes.indices.contains(editingTrack) ? barShapes[editingTrack] : Instrument.vocalM.possibleTrajectoryIDs
    }

    /// Keys 1–8: the nth shape tile. New trajectories are drawn with it, and a single selected
    /// trajectory changes to it, as clicking the tile does.
    func chooseShape(number n: Int) {
        let shapes = editingTrackShapes
        guard shapes.indices.contains(n - 1) else { return }
        let id = shapes[n - 1]
        // As a shape pressed in the bar or the panel: sets the drawing shape and, with one
        // trajectory selected in Select (or clicked in Draw), gives it this shape.
        pickShape(id)
    }

    /// "2 · Hand": a track as the bar names it.
    func trackLabel(_ track: Int) -> String {
        barTracks.first { $0.id == track }.map { "\($0.id + 1) · \($0.name)" } ?? "\(track + 1)"
    }

    /// The editing track's own title ("" when it shows its instrument).
    var editingTrackTitle: String {
        guard let m = piece?.model, m.trackTitles.indices.contains(editingTrack) else { return "" }
        return m.trackTitles[editingTrack]
    }

    /// Add the model's transcription (its Piece JSON, phrases already divided) as a new track
    /// titled "Model" and switch to it. Returns the track's index and its phrases as added (JSON),
    /// for the training-pair store.
    @discardableResult
    func addModelTrack(from file: URL, title: String = "Model") throws -> (index: Int, phrases: Data) {
        let modelPiece = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: file)))
        guard let phrases = modelPiece.phraseGrid.first, !phrases.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var index: Int?
        applyEdit("Add model track") { index = $0.addTrack(instrument: modelTrackInstrument, title: title, phrases: phrases) }
        guard let index, let model = piece?.model else { throw CocoaError(.fileWriteUnknown) }
        editingTrack = index
        return (index, Self.trackJSON(model, index))
    }

    /// One track's phrases as the file stores them (`phraseGrid[track]`).
    nonisolated static func trackJSON(_ piece: Piece, _ track: Int) -> Data {
        guard let grid = piece.toJSON().objectValue?["phraseGrid"]?.arrayValue, grid.indices.contains(track) else { return Data("[]".utf8) }
        return grid[track].serializedData()
    }
}
