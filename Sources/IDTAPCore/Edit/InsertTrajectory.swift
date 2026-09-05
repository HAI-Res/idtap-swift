// insertSilentTrajLeft / Right, insertFixedTrajLeft / Right (TranscriptionLayer.vue:3941-4170).

import Foundation

public extension Piece {

    /// The web's default insert length, shrunk to a tenth of a short trajectory.
    static func insertDuration(for traj: Trajectory, requested dur: Double = 0.1) -> Double {
        traj.durTot < 0.2 ? 0.1 * traj.durTot : dur
    }

    /// Carves `dur` of silence off the START of the trajectory and inserts it as a silent
    /// trajectory before it. Refuses on a silent trajectory or when the previous trajectory on
    /// the string is already silent.
    mutating func insertSilentTrajectoryLeft(at loc: TrajectoryLocation, duration: Double = 0.1) throws {
        let traj = try requireTrajectory(at: loc)
        guard traj.id != 12 else { throw EditError.silentTrajectory }
        if let prev = previousLocation(onSameString: loc), trajectory(at: prev)?.id == 12 {
            throw EditError.neighbourAlreadySilent
        }
        let dur = Piece.insertDuration(for: traj, requested: duration)
        let silent = Trajectory(id: 12, pitches: [], durTot: dur, fundID12: raga.fundamental,
                                instrumentation: instrumentation[loc.track])
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].shortenFromStart(by: dur)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].insert(silent, at: loc.trajIdx)
        settleAfterEdit(track: loc.track)
    }

    /// Carves `dur` of silence off the END of the trajectory and inserts it after it.
    mutating func insertSilentTrajectoryRight(at loc: TrajectoryLocation, duration: Double = 0.1) throws {
        let traj = try requireTrajectory(at: loc)
        guard traj.id != 12 else { throw EditError.silentTrajectory }
        if let next = nextLocation(onSameString: loc), trajectory(at: next)?.id == 12 {
            throw EditError.neighbourAlreadySilent
        }
        let dur = Piece.insertDuration(for: traj, requested: duration)
        let silent = Trajectory(id: 12, pitches: [], durTot: dur, fundID12: raga.fundamental,
                                instrumentation: instrumentation[loc.track])
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].shortenFromEnd(by: dur)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].insert(silent, at: loc.trajIdx + 1)
        settleAfterEdit(track: loc.track)
    }

    /// Splits a fixed-pitch trajectory of `dur` off the START of a non-fixed trajectory, on its
    /// first pitch. The pluck (if any) and the starting consonant move to the new trajectory.
    mutating func insertFixedTrajectoryLeft(at loc: TrajectoryLocation, duration: Double = 0.1) throws {
        var traj = try requireTrajectory(at: loc)
        guard traj.id != 0 else { throw EditError.fixedTrajectory }
        let dur = Piece.insertDuration(for: traj, requested: duration)
        let first = traj.pitches.first ?? Pitch(fundamental: raga.fundamental, ratios: raga.stratifiedRatios)
        let art = traj.articulations["0.00"]
        let newArts: [String: Articulation] = art?.name == "pluck"
            ? ["0.00": Articulation(name: "pluck", stroke: "d", strokeNickname: "da")]
            : [:]
        let newTraj = Trajectory(id: 0, pitches: [first, first], durTot: dur, articulations: newArts,
                                 instrumentation: instrumentation[loc.track],
                                 vowel: traj.vowel, vowelIpa: traj.vowelIpa, vowelHindi: traj.vowelHindi,
                                 vowelEngTrans: traj.vowelEngTrans,
                                 startConsonant: traj.startConsonant,
                                 startConsonantHindi: traj.startConsonantHindi,
                                 startConsonantIpa: traj.startConsonantIpa,
                                 startConsonantEngTrans: traj.startConsonantEngTrans)
        traj.startConsonant = nil
        traj.startConsonantHindi = nil
        traj.startConsonantIpa = nil
        traj.startConsonantEngTrans = nil
        if let art, art.name == "consonant" || art.name == "pluck" {
            traj.articulations.removeValue(forKey: "0.00")
        }
        traj.shortenFromStart(by: dur)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = traj
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].insert(newTraj, at: loc.trajIdx)
        settleAfterEdit(track: loc.track)
    }

    /// Splits a fixed-pitch trajectory of `dur` off the END of a non-fixed trajectory, on its
    /// last pitch, with no articulations. The ending consonant moves to the new trajectory.
    mutating func insertFixedTrajectoryRight(at loc: TrajectoryLocation, duration: Double = 0.1) throws {
        var traj = try requireTrajectory(at: loc)
        guard traj.id != 0 else { throw EditError.fixedTrajectory }
        let dur = Piece.insertDuration(for: traj, requested: duration)
        let last = traj.pitches.last ?? Pitch(fundamental: raga.fundamental, ratios: raga.stratifiedRatios)
        let newTraj = Trajectory(id: 0, pitches: [last, last], durTot: dur, articulations: [:],
                                 instrumentation: instrumentation[loc.track],
                                 vowel: traj.vowel, vowelIpa: traj.vowelIpa, vowelHindi: traj.vowelHindi,
                                 vowelEngTrans: traj.vowelEngTrans,
                                 endConsonant: traj.endConsonant,
                                 endConsonantHindi: traj.endConsonantHindi,
                                 endConsonantIpa: traj.endConsonantIpa,
                                 endConsonantEngTrans: traj.endConsonantEngTrans)
        traj.endConsonant = nil
        traj.endConsonantHindi = nil
        traj.endConsonantIpa = nil
        traj.endConsonantEngTrans = nil
        if traj.articulations["1.00"]?.name == "consonant" {
            traj.articulations.removeValue(forKey: "1.00")
        }
        traj.shortenFromEnd(by: dur)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = traj
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].insert(newTraj, at: loc.trajIdx + 1)
        settleAfterEdit(track: loc.track)
    }
}
