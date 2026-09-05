// deleteTrajs (TranscriptionLayer.vue:3242): a deleted trajectory becomes silence of the same
// length, then the phrase's silences are consolidated.

import Foundation

public extension Piece {

    /// Replaces every trajectory at `locations` with a silent one of the same duration, on the
    /// same string, then consolidates runs of silence in each affected phrase. A location that
    /// no longer exists is an error; nothing is changed in that case.
    mutating func deleteTrajectories(at locations: [TrajectoryLocation]) throws {
        for loc in locations { _ = try requireTrajectory(at: loc) }
        var affected: [(track: Int, phraseIdx: Int)] = []
        for loc in locations {
            let traj = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx]
            let silent = Trajectory(id: 12, pitches: [], durTot: traj.durTot,
                                    num: traj.num,
                                    fundID12: traj.fundID12 ?? raga.fundamental,
                                    instrumentation: instrumentation[loc.track])
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = silent
            if !affected.contains(where: { $0.track == loc.track && $0.phraseIdx == loc.phraseIdx }) {
                affected.append((loc.track, loc.phraseIdx))
            }
        }
        for (t, p) in affected {
            phraseGrid[t][p].consolidateSilentTrajs()
        }
        settleAfterEdit()
    }

    mutating func deleteTrajectory(at location: TrajectoryLocation) throws {
        try deleteTrajectories(at: [location])
    }
}
