// durationsOfFixedPitches (trajectory.ts:699, piece.ts:76/1298) and proportionsOfFixedPitches:
// how long each pitch is held steady, per trajectory shape.

import Foundation

/// How a pitch is named in an analysis result. JavaScript keys objects by string, so results
/// are `[String: Double]` keyed by the spelling of the chosen output.
public enum PitchOutputType: String, Sendable {
    case pitchNumber, chroma, scaleDegree, sargamLetter, octavedSargamLetter, octavedScaleDegree
}

public enum CountType: Sendable { case cumulative, proportional }

public extension Pitch {
    /// pitch.ts `octavedScaleDegree`: the 1-based degree with the octave's combining mark.
    var octavedScaleDegree: String {
        let marks: [Int: String] = [-3: "\u{20E8}", -2: "\u{0324}", -1: "\u{0323}", 1: "\u{0307}", 2: "\u{0308}", 3: "\u{20DB}"]
        return String(scaleDegree) + (marks[oct] ?? "")
    }
}

public extension Trajectory {

    /// Seconds each steady pitch is held in this trajectory, keyed by pitch number: the whole
    /// duration for fixed and vibrato shapes; a bend only when both ends agree; the flat part of a
    /// ladle; equal neighbours of a multi-bend; and each pitch's segment of the krintin family.
    func durationsOfFixedPitches(outputType: PitchOutputType = .pitchNumber) -> [String: Double] {
        var durs: [Int: Double] = [:]
        func add(_ n: Int, _ d: Double) { durs[n, default: 0] += d }
        let da = durArray ?? []
        switch id {
        case 0, 13:
            if let p = pitches.first { durs[p.numberedPitch] = durTot }
        case 1, 2, 3:
            if pitches.count > 1, pitches[0].numberedPitch == pitches[1].numberedPitch { durs[pitches[0].numberedPitch] = durTot }
        case 4, 5:
            guard pitches.count > 2, da.count > 1 else { break }
            let p0 = pitches[0].numberedPitch, p1 = pitches[1].numberedPitch, p2 = pitches[2].numberedPitch
            if p0 == p1 { durs[p0] = durTot * da[0] } else if p1 == p2 { add(p1, durTot * da[1]) }
        case 6:
            var last: Int? = nil
            for (i, p) in pitches.enumerated() {
                let n = p.numberedPitch
                if n == last, da.indices.contains(i - 1) { add(n, durTot * da[i - 1]) }
                last = n
            }
        case 7, 8, 9, 10, 11:
            for (i, p) in pitches.enumerated() where da.indices.contains(i) { add(p.numberedPitch, durTot * da[i]) }
        default:
            break
        }
        return Trajectory.relabel(durs, outputType)
    }

    /// Re-keys pitch-number durations for another output. DIVERGENCE (deliberate): the
    /// reference overwrites when two pitch numbers share a chroma / degree / letter; here they sum.
    static func relabel(_ durs: [Int: Double], _ outputType: PitchOutputType) -> [String: Double] {
        var out: [String: Double] = [:]
        for (n, d) in durs {
            let key: String
            switch outputType {
            case .pitchNumber: key = String(n)
            case .chroma: key = String(Pitch.pitchNumberToChroma(n))
            case .scaleDegree: key = String(Pitch.chromaToScaleDegree(Pitch.pitchNumberToChroma(n)).degree)
            case .sargamLetter: key = Pitch.fromPitchNumber(n).sargamLetter
            case .octavedSargamLetter: key = Pitch.fromPitchNumber(n).octavedSargamLetter
            case .octavedScaleDegree: key = Pitch.fromPitchNumber(n).octavedScaleDegree
            }
            out[key, default: 0] += d
        }
        return out
    }
}

/// piece.ts module-level `durationsOfFixedPitches`: summed over trajectories, optionally
/// normalised to proportions of the total held time.
public func fixedPitchDurations(of trajs: [Trajectory], outputType: PitchOutputType = .pitchNumber,
                                countType: CountType = .cumulative) -> [String: Double] {
    var out: [String: Double] = [:]
    for t in trajs { for (k, v) in t.durationsOfFixedPitches(outputType: outputType) { out[k, default: 0] += v } }
    if countType == .proportional {
        let total = out.values.reduce(0, +)
        if total > 0 { for k in out.keys { out[k]! /= total } }
    }
    return out
}

public extension Piece {
    func durationsOfFixedPitches(track: Int = 0, stringIdx: Int = 0,
                                 outputType: PitchOutputType = .pitchNumber) -> [String: Double] {
        fixedPitchDurations(of: allTrajectories(track: track, stringIdx: stringIdx), outputType: outputType)
    }

    func proportionsOfFixedPitches(track: Int = 0, outputType: PitchOutputType = .pitchNumber) -> [String: Double] {
        fixedPitchDurations(of: allTrajectories(track: track), outputType: outputType, countType: .proportional)
    }

    /// piece.ts `allPitches({ pitchNumber: true })`.
    func allPitchNumbers(track: Int = 0, repetition: Bool = true) -> [Int] {
        allPitches(track: track, repetition: repetition).map(\.numberedPitch)
    }
}
