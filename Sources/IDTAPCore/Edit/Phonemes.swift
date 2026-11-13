// Vowel and consonant editing: trajectory.ts updateVowel (:854), addConsonant (:644),
// changeConsonant (:671), removeConsonant (:622), driven as EditorComponent.vue's
// vowelEmit / startConsonantEmit / endConsonantEmit drive them. The transliteration tables
// are the reference's, byte for byte (see HANDOFF for the three entries that are wrong there
// and therefore wrong here).

import Foundation

public extension Trajectory {

    /// trajectory.ts `updateVowel`: sets the ISO-15919 vowel and its three spellings.
    mutating func updateVowel(_ vIso: String) throws {
        guard let idx = Trajectory.vIsos.firstIndex(of: vIso) else { throw EditError.notEditable("unknown vowel \(vIso)") }
        vowel = vIso
        vowelHindi = Trajectory.vHindis[idx]
        vowelIpa = Trajectory.vIpas[idx]
        vowelEngTrans = Trajectory.vEngTrans[idx]
    }

    /// `addConsonant`: sets the consonant fields and the consonant articulation at "0.00"
    /// (start) or "1.00" (end), replacing whatever articulation was there.
    mutating func addConsonant(_ consonant: String, start: Bool = true) throws {
        guard let idx = Trajectory.cIsos.firstIndex(of: consonant) else {
            throw EditError.notEditable("unknown consonant \(consonant)")
        }
        let hindi = Trajectory.cHindis[idx], ipa = Trajectory.cIpas[idx], eng = Trajectory.cEngTrans[idx]
        let art = Articulation(name: "consonant", stroke: consonant, hindi: hindi, ipa: ipa, engTrans: eng)
        if start {
            startConsonant = consonant; startConsonantHindi = hindi; startConsonantIpa = ipa; startConsonantEngTrans = eng
            articulations["0.00"] = art
        } else {
            endConsonant = consonant; endConsonantHindi = hindi; endConsonantIpa = ipa; endConsonantEngTrans = eng
            articulations["1.00"] = art
        }
    }

    /// `changeConsonant`: re-spells an existing consonant in place. Without an existing
    /// articulation it behaves as `addConsonant` (the web would fault).
    mutating func changeConsonant(_ consonant: String, start: Bool = true) throws {
        let key = start ? "0.00" : "1.00"
        guard var art = articulations[key], art.name == "consonant" else {
            try addConsonant(consonant, start: start)
            return
        }
        guard let idx = Trajectory.cIsos.firstIndex(of: consonant) else {
            throw EditError.notEditable("unknown consonant \(consonant)")
        }
        let hindi = Trajectory.cHindis[idx], ipa = Trajectory.cIpas[idx], eng = Trajectory.cEngTrans[idx]
        art.stroke = consonant; art.hindi = hindi; art.ipa = ipa; art.engTrans = eng
        articulations[key] = art
        if start {
            startConsonant = consonant; startConsonantHindi = hindi; startConsonantIpa = ipa; startConsonantEngTrans = eng
        } else {
            endConsonant = consonant; endConsonantHindi = hindi; endConsonantIpa = ipa; endConsonantEngTrans = eng
        }
    }

    /// `removeConsonant`: clears the fields and the consonant articulation (a pluck or dampen
    /// at the same key is left alone).
    mutating func removeConsonant(start: Bool = true) {
        let key = start ? "0.00" : "1.00"
        if start {
            startConsonant = nil; startConsonantHindi = nil; startConsonantIpa = nil; startConsonantEngTrans = nil
        } else {
            endConsonant = nil; endConsonantHindi = nil; endConsonantIpa = nil; endConsonantEngTrans = nil
        }
        if articulations[key]?.name == "consonant" { articulations.removeValue(forKey: key) }
    }
}

public extension Piece {

    /// vowelEmit. On a phrase that carries the syllable tier the edit goes through the tier
    /// (PROP-8: the projection owns the legacy fields there), with the legacy meaning kept:
    /// the trajectory gets the vowel, and the syllable it sat in is cut around it.
    mutating func setVowel(at loc: TrajectoryLocation, _ vIso: String) throws {
        let before = try requireTrajectory(at: loc)
        try requireLegacyEditable(loc)
        try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].updateVowel(vIso)
        // Its vowel already: no boundary to cut (the legacy fields are the projection here).
        guard carriesSyllableTier(loc), before.vowel != vIso else { return }
        let next = nextInSameSyllable(loc)
        splitSyllable(at: loc)
        if let next { splitSyllable(at: next) }
        updateSyllable(startingAt: loc) { $0.setVowel(vIso, source: "human") }
        applySyllableProjection(track: loc.track)
    }

    /// startConsonantEmit: nil removes, a new one adds, an existing one is changed.
    mutating func setStartConsonant(at loc: TrajectoryLocation, _ consonant: String?) throws {
        try setConsonant(at: loc, consonant, start: true)
    }

    /// endConsonantEmit.
    mutating func setEndConsonant(at loc: TrajectoryLocation, _ consonant: String?) throws {
        try setConsonant(at: loc, consonant, start: false)
    }

    private mutating func setConsonant(at loc: TrajectoryLocation, _ consonant: String?, start: Bool) throws {
        let traj = try requireTrajectory(at: loc)
        try requireLegacyEditable(loc)
        if let consonant {
            let existing = start ? traj.startConsonant : traj.endConsonant
            if existing == nil {
                try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].addConsonant(consonant, start: start)
            } else {
                try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].changeConsonant(consonant, start: start)
            }
        } else {
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].removeConsonant(start: start)
        }
        guard carriesSyllableTier(loc) else { return }
        let uid = traj.uniqueId
        if start {
            // A start consonant starts a syllable (as firstTrajIdxs reads it).
            if let consonant {
                splitSyllable(at: loc)
                updateSyllable(startingAt: loc) { $0.onset = .single(consonant) }
            } else if syllableSpan(containing: loc)?.syllable.anchorTraj == uid {
                updateSyllable(startingAt: loc) { $0.onset = nil }
            }
        } else if let span = syllableSpan(containing: loc) {
            // An end consonant ends one: whatever followed in the syllable starts a new one.
            if let consonant {
                if let next = nextInSameSyllable(loc) { splitSyllable(at: next) }
                updateSyllable(anchor: span.syllable.anchorTraj, track: loc.track) { $0.coda = .single(consonant) }
            } else if let last = span.trajs.last, last.p == loc.phraseIdx, last.i == loc.trajIdx {
                updateSyllable(anchor: span.syllable.anchorTraj, track: loc.track) { $0.coda = nil }
            }
        }
        applySyllableProjection(track: loc.track)
    }

    /// The vowel and consonant editors write hindi-urdu keys. A piece in another pack keeps
    /// its phonemes in the syllable tier only, whose editor is not built yet, so they are
    /// not editable here (the legacy fields would be wiped by the projection anyway).
    private func requireLegacyEditable(_ loc: TrajectoryLocation) throws {
        guard carriesSyllableTier(loc) || syllableTierEnabled else { return }
        let id = pack?.id ?? TranscriptionSystem.phonology(system)
        if id != PhonemePack.legacyPackID {
            throw EditError.notEditable("this piece's syllables use the \(id) phoneme pack, which has no editor yet")
        }
    }

    // MARK: Syllable-tier helpers for the legacy editors

    /// The span (on the effective syllables) that covers `loc`, if any.
    internal func syllableSpan(containing loc: TrajectoryLocation) -> SyllableSpan? {
        syllableSpans(track: loc.track).spans.first { span in
            span.trajs.contains { $0.p == loc.phraseIdx && $0.i == loc.trajIdx }
        }
    }

    /// The trajectory after `loc` in the same syllable, if the syllable continues past it.
    internal func nextInSameSyllable(_ loc: TrajectoryLocation) -> TrajectoryLocation? {
        guard let span = syllableSpan(containing: loc),
              let at = span.trajs.firstIndex(where: { $0.p == loc.phraseIdx && $0.i == loc.trajIdx }),
              at + 1 < span.trajs.count else { return nil }
        let n = span.trajs[at + 1]
        return TrajectoryLocation(track: loc.track, phraseIdx: n.p, stringIdx: 0, trajIdx: n.i)
    }

    /// Makes `loc` start a syllable. Inside one, the new syllable continues its vowel and
    /// takes its coda (the coda sits on the last trajectory, which is now in the new part);
    /// on an uncovered trajectory it is an empty syllable. Only phrases that carry the tier
    /// gain syllables.
    internal mutating func splitSyllable(at loc: TrajectoryLocation) {
        guard carriesSyllableTier(loc) else { return }
        let uid = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[0][loc.trajIdx].uniqueId
        let span = syllableSpan(containing: loc)
        if span?.syllable.anchorTraj == uid { return }
        var new = Syllable(anchor: uid, lyricVowel: nil, source: "human")
        if let s = span?.syllable {
            new.setVowel(s.lyricVowel, source: "human")
            if let n = s.json["nucleus"] { new.json["nucleus"] = n }
            if let coda = s.json["coda"] {
                new.json["coda"] = coda
                updateSyllable(anchor: s.anchorTraj, track: loc.track) { $0.coda = nil }
            }
        }
        insertSyllables([new], track: loc.track, phraseIdx: loc.phraseIdx)
    }

    internal mutating func updateSyllable(startingAt loc: TrajectoryLocation, _ change: (inout Syllable) -> Void) {
        let uid = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[0][loc.trajIdx].uniqueId
        updateSyllable(anchor: uid, track: loc.track, change)
    }

    /// Applies `change` to the persisted syllable anchored on `anchor` (none when the
    /// syllable is only an in-memory heal of a phrase that does not carry the tier).
    internal mutating func updateSyllable(anchor: String, track k: Int, _ change: (inout Syllable) -> Void) {
        for p in phraseGrid[k].indices {
            guard var list = phraseGrid[k][p].syllables,
                  let i = list.firstIndex(where: { $0.anchorTraj == anchor }) else { continue }
            change(&list[i])
            phraseGrid[k][p].syllables = list
            return
        }
    }
}
