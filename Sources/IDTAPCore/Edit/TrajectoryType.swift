// mutateTraj (TranscriptionLayer.vue:7878): re-type a trajectory by round-tripping it through
// its JSON with a new id, so the constructor re-derives everything the id implies — durArray
// defaults for the new shape, the krintin family's implied articulations, the default v2
// `vibObj` for a vibrato (the wire carries one only on id 13, PROP-6b, so a tuned vibrato does
// not survive a retype away and back) — while pitches, duration, slope, phonemes and identity
// carry over.

import Foundation

public extension Piece {

    /// Trajectory ids the model knows: 0…13 with 11 (Slide) included; 12 is silence.
    static let trajectoryIds = Array(0...13)

    /// How many `durArray` segments a shape expects for a given pitch count; nil when the shape
    /// does not care (silence).
    static func segmentCount(forId id: Int, pitchCount: Int) -> Int? {
        switch id {
        case 0...3, 13: return 1
        case 4, 5, 7, 11: return 2
        case 6: return max(pitchCount - 1, 1)
        case 8: return 3
        case 9: return 4
        case 10: return 6
        default: return nil
        }
    }

    /// Changes the shape of a trajectory in place (same uniqueId, same slot).
    /// DIVERGENCE (deliberate): the web keeps the old `durArray` whatever the new shape, so a
    /// bend re-typed as a krintin gets one segment and no hammer; here a `durArray` whose
    /// length does not fit the new shape is dropped so the shape's defaults apply, and a
    /// re-type to silence drops the pitches (the web keeps them until the next reload).
    mutating func retypeTrajectory(at loc: TrajectoryLocation, to id: Int) throws {
        let traj = try requireTrajectory(at: loc)
        guard Piece.trajectoryIds.contains(id) else { throw EditError.notEditable("no trajectory id \(id)") }
        guard var obj = traj.toJSON().objectValue else { return }
        obj["id"] = .number(Double(id))
        if let expected = Piece.segmentCount(forId: id, pitchCount: traj.pitches.count),
           (traj.durArray?.count ?? 0) != expected {
            // Single-segment shapes get [1] outright (a vibrato has no constructor default).
            if expected == 1 { obj["durArray"] = .array([.number(1)]) } else { obj.removeValue(forKey: "durArray") }
        }
        if id == 12 { obj["pitches"] = .array([]) }
        let ratios = raga.stratifiedRatios
        let instrument = instrumentation.indices.contains(loc.track) ? instrumentation[loc.track] : nil
        var retyped = Trajectory.fromJSON(.object(obj), ratios: ratios, fundamental: raga.fundamental,
                                          instrument: instrument)
        // toJSON strips `instrumentation`; keep the model's.
        retyped.instrumentation = traj.instrumentation
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = retyped
        // A new silence next to an old one is one silence (the loader would merge them anyway).
        if id == 12 { phraseGrid[loc.track][loc.phraseIdx].consolidateSilentTrajs() }
        settleAfterEdit(track: loc.track)
    }

    /// The vibrato parameters (alterVibObj).
    mutating func setVibrato(at loc: TrajectoryLocation, _ vibObj: VibratoObject) throws {
        _ = try requireTrajectory(at: loc)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].vibObj = vibObj
    }

    /// dampenEmit: a dampen articulation at the end of the trajectory, or none.
    mutating func setDampen(at loc: TrajectoryLocation, _ dampen: Bool) throws {
        _ = try requireTrajectory(at: loc)
        if dampen {
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations["1.00"] = Articulation(name: "dampen")
        } else if phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations["1.00"] != nil {
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations.removeValue(forKey: "1.00")
        }
    }
}
