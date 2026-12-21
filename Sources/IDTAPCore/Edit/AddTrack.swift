// Adding a track to a piece: one file holding several transcriptions of the same recording,
// e.g. the model's and a hand transcription (issue #17). The web has no "add track" edit; the
// result is what a piece made with that many tracks looks like, so it loads there unchanged.

import Foundation

public extension Piece {

    /// Add a track after the existing (modelled) ones and return its index.
    ///
    /// - `phrases`: the new track's phrases, e.g. from a model transcription of this piece's
    ///   recording. `nil` gives an empty track: one silence over the whole piece.
    ///
    /// Every per-track list grows in step (instrumentation and its stored labels, titles, the
    /// phrase and duration grids, the section categorisations). If the new phrases run shorter
    /// than the piece they end in a silence; if they run longer, every track is lengthened to
    /// match (`extend(toDuration:)`, which never shortens).
    @discardableResult
    mutating func addTrack(instrument: Instrument, title: String, phrases newPhrases: [Phrase]? = nil) -> Int {
        let index = instrumentation.count
        let pieceDur = durTot ?? phraseGrid.map { $0.reduce(0) { $0 + ($1.durTot ?? 0) } }.max() ?? 0
        var phrases = newPhrases ?? []
        if phrases.isEmpty {
            let empty = Piece.newTranscription(title: title, ragaName: raga.name, fundamental: raga.fundamental,
                                               instrument: instrument, duration: pieceDur)
            phrases = empty.phraseGrid[0]
        }
        let newDur = phrases.reduce(0) { $0 + ($1.durTot ?? 0) }
        for i in phrases.indices {
            phrases[i].instrumentation = [instrument.rawValue]
            if i == 0 { phrases[i].isSectionStart = true }
        }

        instrumentation.append(instrument)        // didSet keeps the stored labels of the others
        while trackTitles.count < index { trackTitles.append("") }
        trackTitles.append(title)
        phraseGrid.append(phrases)
        durArrayGrid.append([])                   // rebuilt by settleAfterEdit
        // One categorisation per section start. A web-saved multi-track piece can carry an
        // extra trailing row (piece.ts appends one per extra instrument); the new track's
        // index may already hold such a row, which it then replaces.
        let row = phrases.filter { $0.isSectionStart == true }.map { _ in Piece.initSecCategorization() }
        if sectionCatGrid.count > index { sectionCatGrid[index] = row } else {
            while sectionCatGrid.count < index { sectionCatGrid.append([]) }
            sectionCatGrid.append(row)
        }
        let adHoc = row.map { _ in [String]() }
        if adHocSectionCatGrid.count > index { adHocSectionCatGrid[index] = adHoc } else {
            while adHocSectionCatGrid.count < index { adHocSectionCatGrid.append([]) }
            adHocSectionCatGrid.append(adHoc)
        }

        settleAfterEdit(track: index)
        let total = max(pieceDur, newDur)
        extend(toDuration: total)                 // a short track ends in silence; a long one lengthens all
        durTot = total
        return index
    }

    /// Give a track a title (#17), e.g. "Model" or the transcriber's name. An empty title
    /// shows the track's instrument instead, as the web does.
    mutating func renameTrack(_ track: Int, title: String) {
        guard instrumentation.indices.contains(track) else { return }
        while trackTitles.count < instrumentation.count { trackTitles.append("") }
        trackTitles[track] = title.trimmingCharacters(in: .whitespaces)
    }

    /// Delete a track (#17). Every per-track list shrinks in step; assemblages lose the
    /// track's phrases (a descriptor naming a phrase the piece no longer has would not load),
    /// and one left with none is dropped. The last track cannot be deleted.
    mutating func removeTrack(_ track: Int) throws {
        guard instrumentation.count > 1, instrumentation.indices.contains(track) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: 0)
        }
        let gone = Set(phraseGrid[track].map(\.uniqueId))
        if storedInstrumentationLabels.indices.contains(track) { storedInstrumentationLabels.remove(at: track) }
        instrumentation.remove(at: track)         // didSet re-derives the labels from the shifted list
        if trackTitles.indices.contains(track) { trackTitles.remove(at: track) }
        phraseGrid.remove(at: track)
        if durArrayGrid.indices.contains(track) { durArrayGrid.remove(at: track) }
        if sectionCatGrid.indices.contains(track) { sectionCatGrid.remove(at: track) }
        if adHocSectionCatGrid.indices.contains(track) { adHocSectionCatGrid.remove(at: track) }
        if syllableCoverage.indices.contains(track) { syllableCoverage.remove(at: track) }
        renumberFormantTracks(removing: track)
        if var lyrics = lyricsTextJSON?.arrayValue, lyrics.indices.contains(track) {
            lyrics.remove(at: track); lyricsTextJSON = .array(lyrics)
        }
        assemblageDescriptors = assemblageDescriptors.compactMap { d in
            guard var o = d.objectValue else { return d }
            let strands = (o["strands"]?.arrayValue ?? []).map { st -> JSONValue in
                guard var so = st.objectValue else { return st }
                so["phraseIDs"] = .strings((st.strings("phraseIDs") ?? []).filter { !gone.contains($0) })
                return .object(so)
            }
            let loose = (d.strings("loosePhraseIDs") ?? []).filter { !gone.contains($0) }
            let had = (d.array("strands") ?? []).flatMap { $0.strings("phraseIDs") ?? [] } + (d.strings("loosePhraseIDs") ?? [])
            let left = strands.flatMap { $0.strings("phraseIDs") ?? [] } + loose
            if !had.isEmpty && left.isEmpty { return nil }
            o["strands"] = .array(strands); o["loosePhraseIDs"] = .strings(loose)
            return .object(o)
        }
    }
}
