import Foundation

public extension Piece {

    /// Cuts the trajectory at `loc` in two at absolute `time`, leaving a new dot where they
    /// meet. Each half becomes the simplest shape that follows its part of the curve (a Fixed
    /// stays two Fixeds; a Bend's halves are fitted as a drawn curve is, see `StrokeFit`), so
    /// the line looks the same. The ends keep their exact pitches, so the neighbours still meet
    /// them. The vowel goes to both halves; the starting consonant and the articulations up to
    /// the cut go to the first, the ending consonant and later articulations to the second.
    /// Only the gliding shapes (Fixed, Bends, Ladles, Simple Multiple: ids 0–6) can be cut.
    /// Returns the two halves' ids (the first keeps the original's identity).
    @discardableResult
    mutating func splitTrajectory(at loc: TrajectoryLocation, time: Double) throws -> [String] {
        let traj = try requireTrajectory(at: loc)
        guard (0...6).contains(traj.id), !traj.pitches.isEmpty else {
            throw EditError.notEditable("only a Fixed note, a Bend, a Ladle or a Simple Multiple can be cut in two")
        }
        let start = absoluteStart(of: loc)
        let x = (time - start) / traj.durTot
        // Not on (or right beside) an end: there'd be nothing on one side.
        let minPart = max(0.02 / max(traj.durTot, 1e-9), 0.02)
        guard x > minPart, x < 1 - minPart else { throw EditError.notEditable("too close to an end to cut") }

        func half(_ x0: Double, _ x1: Double, first: Bool) -> Trajectory {
            let dur = traj.durTot * (x1 - x0)
            let samples = (0...48).map { i -> TrajectoryPoint in
                let u = x0 + (x1 - x0) * Double(i) / 48
                return TrajectoryPoint(time: Double(i) / 48, logFreq: traj.compute(u, logScale: true))
            }
            let fit = traj.id == 0 ? nil : StrokeFit.fit(samples, tolerance: 0.004)
            let id = fit?.id ?? 0
            var lfs = fit?.points.map(\.logFreq) ?? [samples[0].logFreq]
            let knotTimes = fit?.points.map(\.time) ?? [0, 1]
            var pitches = lfs.map { raga.pitchFromLogFreq($0) }
            // Exact ends: the original's outer pitches, and the cut's pitch shared by both.
            let cut = raga.pitchFromLogFreq(traj.compute(x, logScale: true))
            if id == 0 {
                pitches = [traj.id == 0 ? traj.pitches[0] : (first ? traj.pitches[0] : traj.pitches[traj.pitches.count - 1])]
                lfs = [pitches[0].logFreq]
            } else {
                pitches[0] = first ? traj.pitches[0] : cut
                pitches[pitches.count - 1] = first ? cut : traj.pitches[traj.pitches.count - 1]
            }
            let da: [Double] = id == 0 ? [1] : (1..<knotTimes.count).map { knotTimes[$0] - knotTimes[$0 - 1] }
            var arts: [String: Articulation] = [:]
            for (key, art) in traj.articulations {
                guard let t = Double(key) else { if first { arts[key] = art }; continue }
                let inside = first ? t <= x : t > x
                guard inside else { continue }
                arts[String(format: "%.2f", min(1, max(0, (t - x0) / (x1 - x0))))] = art
            }
            var t = Trajectory(id: id, pitches: pitches, durTot: dur, durArray: da, slope: traj.slope,
                               articulations: arts, fundID12: traj.fundID12, instrumentation: traj.instrumentation,
                               vowel: traj.vowel, vowelIpa: traj.vowelIpa, vowelHindi: traj.vowelHindi,
                               vowelEngTrans: traj.vowelEngTrans, groupId: first ? traj.groupId : nil,
                               uniqueId: first ? traj.uniqueId : nil)
            if first {
                t.startConsonant = traj.startConsonant
                t.startConsonantHindi = traj.startConsonantHindi
                t.startConsonantIpa = traj.startConsonantIpa
                t.startConsonantEngTrans = traj.startConsonantEngTrans
            } else {
                t.endConsonant = traj.endConsonant
                t.endConsonantHindi = traj.endConsonantHindi
                t.endConsonantIpa = traj.endConsonantIpa
                t.endConsonantEngTrans = traj.endConsonantEngTrans
            }
            return t
        }
        let parts = [half(0, x, first: true), half(x, 1, first: false)]
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].replaceSubrange(loc.trajIdx...loc.trajIdx, with: parts)
        settleAfterEdit(track: loc.track)
        return parts.map(\.uniqueId)
    }
}
