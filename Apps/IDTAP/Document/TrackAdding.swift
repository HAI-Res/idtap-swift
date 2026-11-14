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
