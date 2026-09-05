// Section (src/ts/model/section.ts) and NoteViewPhrase (noteViewPhrase.ts), with the Piece
// getters that build them (piece.ts:734-760, phrase.ts toNoteViewPhrase).

import Foundation

public struct Section: Equatable, Sendable {
    public var phrases: [Phrase]
    public var categorization: JSONValue
    public var adHocCategorization: [String]

    public init(phrases: [Phrase] = [], categorization: JSONValue? = nil, adHocCategorization: [String] = []) {
        self.phrases = phrases
        self.categorization = categorization ?? Piece.initSecCategorization()
        self.adHocCategorization = adHocCategorization
    }

    public func allPitches(repetition: Bool = true) -> [Pitch] {
        var pitches = phrases.flatMap { $0.allPitches(repetition: true) }
        if !repetition {
            pitches = pitches.enumerated().filter { i, p in
                i == 0 || !(p.swara == pitches[i - 1].swara && p.oct == pitches[i - 1].oct && p.raised == pitches[i - 1].raised)
            }.map(\.element)
        }
        return pitches
    }

    public var trajectories: [Trajectory] { phrases.flatMap(\.trajectories) }
}

public struct NoteViewPhrase: Equatable, Sendable {
    public var pitches: [Pitch]
    public var durTot: Double?
    public var raga: Raga?
    public var startTime: Double?
    public init(pitches: [Pitch] = [], durTot: Double? = nil, raga: Raga? = nil, startTime: Double? = nil) {
        self.pitches = pitches; self.durTot = durTot; self.raga = raga; self.startTime = startTime
    }
}

public extension Phrase {
    /// phrase.ts `toNoteViewPhrase`: the pitches of every non-fixed trajectory, and of fixed ones
    /// that carry an articulation.
    func toNoteViewPhrase() -> NoteViewPhrase {
        var pitches: [Pitch] = []
        for t in trajectories where t.id != 0 || !t.articulations.isEmpty { pitches.append(contentsOf: t.pitches) }
        return NoteViewPhrase(pitches: pitches, durTot: durTot, raga: raga, startTime: startTime)
    }
}

public extension Piece {
    /// piece.ts `sectionsGrid`: each track's phrases sliced at its section starts, paired with the
    /// stored categorisations.
    var sectionsGrid: [[Section]] {
        sectionStartsGridComputed.enumerated().map { i, ss in
            ss.enumerated().map { j, s in
                let end = j == ss.count - 1 ? phraseGrid[i].count : ss[j + 1]
                let slice = s < phraseGrid[i].count ? Array(phraseGrid[i][s..<max(end, s)]) : []
                let cat = sectionCatGrid.indices.contains(i) && sectionCatGrid[i].indices.contains(j) ? sectionCatGrid[i][j] : nil
                let adHoc = adHocSectionCatGrid.indices.contains(i) && adHocSectionCatGrid[i].indices.contains(j) ? adHocSectionCatGrid[i][j] : []
                return Section(phrases: slice, categorization: cat, adHocCategorization: adHoc)
            }
        }
    }

    var sections: [Section] { sectionsGrid.first ?? [] }
}
