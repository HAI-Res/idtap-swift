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

    /// vowelEmit.
    mutating func setVowel(at loc: TrajectoryLocation, _ vIso: String) throws {
        _ = try requireTrajectory(at: loc)
        try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].updateVowel(vIso)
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
        guard let consonant else {
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].removeConsonant(start: start)
            return
        }
        let existing = start ? traj.startConsonant : traj.endConsonant
        if existing == nil {
            try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].addConsonant(consonant, start: start)
        } else {
            try phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].changeConsonant(consonant, start: start)
        }
    }
}
