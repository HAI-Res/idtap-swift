// The drag-dot family: constrainTime (TranscriptionLayer.vue:4284), dragDotMove (:4541),
// updateDurArray / updatePrevTraj / updateNextTraj (:4496), dragDotEnd (:4701) with its pitch
// snapping, nudgeDragDot (:6054), nudgeSlope (:6035) and alterSlope (EditorComponent.vue).
//
// A "dot" is a pitch handle: dot i of a trajectory sits at the start of segment i, dot
// `durArray.count` at the end. Moving dot 0 or the last dot shifts the boundary with the
// neighbouring trajectory (the neighbour absorbs the difference); an inner dot only reshapes
// `durArray`. Every move re-keys the krintin articulations and settles the piece.

import Foundation

public struct DragDotOptions: Equatable, Sendable {
    /// No sounding trajectory or segment may become shorter than this (web `minTrajDur`).
    public var minTrajDur = 0.01
    /// Log-frequency distance under which a dot snaps to a neighbour's pitch (web 0.05).
    public var pitchAttachThreshold = 0.05
    /// Time distance under which a dot across a silence attaches to the trajectory beyond it
    /// (web `minAttachTrajDur` at the default zoom: 0.05 s; it scales with zoom there).
    public var timeAttachThreshold = 0.05
    /// Sargam magnet: when set, the dot's log-frequency snaps to the closest of these.
    public var sargamMagnetLogFreqs: [Double]? = nil
    /// Meter magnet (nudge only): a left/right nudge jumps to the adjacent corporeal pulse of
    /// a meter the dot lies within, instead of moving 10 ms (web `getAdjacentMeterPulse`).
    public var meterMagnet = false
    /// Joined ends move together: when the dragged dot is a trajectory's first or last dot and
    /// the sounding trajectory next to it meets it there (same time, same pitch), that
    /// neighbour's end moves to the new pitch too, so the line stays connected. The web keeps
    /// each trajectory's pitches separate (off, for parity); the app turns it on.
    public var moveJoinedNeighbours = false

    public init() {}
}

public enum NudgeDirection: Sendable { case left, right, up, down }

public extension Raga {
    /// raga.ts `swaraObjects`: the present (swara, raised) pairs in scale order.
    var swaraObjects: [(swara: Int, raised: Bool)] {
        var out: [(Int, Bool)] = []
        for (idx, rule) in ruleSet.enumerated() {
            switch rule {
            case .single(let present): if present { out.append((idx, true)) }
            case .variants(let l, let r):
                if l { out.append((idx, false)) }
                if r { out.append((idx, true)) }
            }
        }
        return out
    }
}

public extension Piece {

    // MARK: - Geometry

    /// Absolute times of the trajectory's dots: its start, each inner boundary, its end.
    func dragDotTimes(at loc: TrajectoryLocation) -> [Double] {
        guard let traj = trajectory(at: loc) else { return [] }
        let start = absoluteStart(of: loc)
        var times = [0.0]
        var acc = 0.0
        for d in traj.durArray ?? [1] { acc += d; times.append(acc) }
        return times.map { start + $0 * traj.durTot }
    }

    /// `constrainTime`: keeps a dragged dot between its neighbours (never closer than
    /// `minTrajDur` to a sounding one, free up to a silent one) and locks the dots that sit on a
    /// phrase division.
    func constrainDragDotTime(at loc: TrajectoryLocation, dot idx: Int, time initTime: Double,
                              options: DragDotOptions = DragDotOptions()) -> Double {
        guard let traj = trajectory(at: loc) else { return initTime }
        let minDur = options.minTrajDur
        let times = dragDotTimes(at: loc)
        var time = initTime
        let phrase = phraseGrid[loc.track][loc.phraseIdx]
        if idx == 0 {
            // Locked on a phrase division; the piece's very first dot too (the web faults there
            // and moves nothing — letting it move would re-anchor phrase 0 at 0 and shift the
            // whole transcription against the recording).
            if loc.trajIdx == 0 { return times[0] }
            var start = 0.0
            var prevTraj: Trajectory? = nil
            if let prevLoc = previousLocation(onSameString: loc) {
                let prev = trajectory(at: prevLoc)!
                prevTraj = prev
                let prevTimes = dragDotTimes(at: prevLoc)
                start = (prev.durArray?.count ?? 1) > 1 ? prevTimes[prevTimes.count - 2] : prevTimes[0]
            }
            if let prevTraj, prevTraj.id == 12 {
                if time < start { time = start }
            } else if time < start + minDur {
                time = start + minDur
            }
            if time > times[1] - minDur { time = times[1] - minDur }
        } else if idx < times.count - 1 {
            if time < times[idx - 1] + minDur { time = times[idx - 1] + minDur }
            if time > times[idx + 1] - minDur { time = times[idx + 1] - minDur }
        } else {
            let strings = phrase.trajectoryGrid
            let isLast = strings.indices.contains(loc.stringIdx) && loc.trajIdx == strings[loc.stringIdx].count - 1
            if isLast && loc.phraseIdx < phraseGrid[loc.track].count - 1 { return times[times.count - 1] }
            if time < times[idx - 1] + minDur { time = times[idx - 1] + minDur }
            var nextEnd = 0.0
            var nextTraj: Trajectory? = nil
            if let nextLoc = nextLocation(onSameString: loc) {
                let next = trajectory(at: nextLoc)!
                nextTraj = next
                let nextTimes = dragDotTimes(at: nextLoc)
                nextEnd = (next.durArray?.count ?? 1) > 1 ? nextTimes[1] : nextTimes[nextTimes.count - 1]
            }
            if let nextTraj, nextTraj.id == 12 {
                if time > nextEnd { time = nextEnd }
            } else if time > nextEnd - minDur {
                time = nextEnd - minDur
            }
        }
        _ = traj
        return time
    }

    // MARK: - Move

    /// The model effect of a drag-dot release: the time is constrained, the pitch snaps to the
    /// sargam magnet or to a neighbour across a silence (`dragDotEnd`), the dot's pitch is
    /// re-quantised through the raga, the durations are redistributed (`dragDotMove`), the
    /// krintin articulations are re-keyed, and the piece settles. Returns the applied
    /// (time, logFreq). DIVERGENCE (deliberate): the web's release applies the attached pitch
    /// but the UN-attached time; here an attachment applies both, as its nudge does — but only
    /// for a dot that really is the trajectory's start or end, and never past the constraints
    /// (a locked division dot stays put).
    @discardableResult
    mutating func moveDragDot(at loc: TrajectoryLocation, dot idx: Int, time requestedTime: Double,
                              logFreq requestedLogFreq: Double,
                              options: DragDotOptions = DragDotOptions()) throws -> (time: Double, logFreq: Double) {
        let traj = try requireTrajectory(at: loc)
        var time = constrainDragDotTime(at: loc, dot: idx, time: requestedTime, options: options)
        var logFreq = requestedLogFreq
        let joined = options.moveJoinedNeighbours ? joinedNeighbours(at: loc, dot: idx) : []
        if let magnet = options.sargamMagnetLogFreqs, !magnet.isEmpty {
            logFreq = magnet.min { abs($0 - logFreq) < abs($1 - logFreq) }!
        } else {
            // A joined neighbour moves along, so snapping to its (old) pitch would pin the dot.
            (time, logFreq) = snapToNeighbours(at: loc, dot: idx, traj: traj, time: time, logFreq: logFreq,
                                               options: options, attachAcrossSilence: true,
                                               snapToAdjacent: joined.isEmpty)
            time = constrainDragDotTime(at: loc, dot: idx, time: time, options: options)
        }
        applyDragDot(at: loc, dot: idx, time: time, logFreq: logFreq, joined: joined)
        return (time, logFreq)
    }

    /// `nudgeDragDot`: 10 ms / 0.0025 log2 per step (×5 when `alted`), through the same
    /// constraints and attachments, or through the sargam magnet for up/down.
    @discardableResult
    mutating func nudgeDragDot(at loc: TrajectoryLocation, dot idx: Int, _ dir: NudgeDirection,
                               alted: Bool = false, sargamMagnet: Bool = false,
                               options: DragDotOptions = DragDotOptions()) throws -> (time: Double, logFreq: Double) {
        let traj = try requireTrajectory(at: loc)
        let times = dragDotTimes(at: loc)
        guard times.indices.contains(idx) else { throw EditError.notEditable("no dot \(idx)") }
        let joined = options.moveJoinedNeighbours ? joinedNeighbours(at: loc, dot: idx) : []
        let mult = alted ? 5.0 : 1.0
        let amt = 0.01 * mult
        let logAmt = 0.0025 * mult
        let curTime = times[idx]
        var newTime = curTime
        let lfs = traj.logFreqs
        var newLogFreq = lfs.indices.contains(idx) ? lfs[idx] : (lfs.last ?? log2(raga.fundamental))
        switch dir {
        case .left:
            let target = (options.meterMagnet ? adjacentMeterPulse(to: curTime, .left) : nil) ?? (curTime - amt)
            newTime = constrainDragDotTime(at: loc, dot: idx, time: target, options: options)
            if idx == 0 {
                (newTime, newLogFreq) = snapToNeighbours(at: loc, dot: idx, traj: traj, time: newTime, logFreq: newLogFreq,
                                                         options: options, attachAcrossSilence: true, snapToAdjacent: false)
                newTime = constrainDragDotTime(at: loc, dot: idx, time: newTime, options: options)
            }
        case .right:
            let target = (options.meterMagnet ? adjacentMeterPulse(to: curTime, .right) : nil) ?? (curTime + amt)
            newTime = constrainDragDotTime(at: loc, dot: idx, time: target, options: options)
            if idx == Piece.lastPitchDot(traj) {
                (newTime, newLogFreq) = snapToNeighbours(at: loc, dot: idx, traj: traj, time: newTime, logFreq: newLogFreq,
                                                         options: options, attachAcrossSilence: true, snapToAdjacent: false)
                newTime = constrainDragDotTime(at: loc, dot: idx, time: newTime, options: options)
            }
        case .up, .down:
            if sargamMagnet, traj.pitches.indices.contains(idx) {
                let cur = traj.pitches[idx]
                let objs = raga.swaraObjects
                guard !objs.isEmpty else { throw EditError.notEditable("the raga has no degrees") }
                // A pitch outside the raga has index −1 in the web: up lands on the first degree
                // an octave up (as there); down would index −2, which the web faults on.
                let sIdx = objs.firstIndex(where: { $0.swara == cur.swara && $0.raised == cur.raised }) ?? -1
                if sIdx < 0 && dir == .down { throw EditError.notEditable("Swara not found in swaraObjects") }
                var oct = cur.oct
                let newIdx: Int
                if dir == .up {
                    newIdx = (sIdx + 1) % objs.count
                    if newIdx == 0 { oct += 1 }
                } else {
                    newIdx = ((sIdx - 1) % objs.count + objs.count) % objs.count
                    if newIdx == objs.count - 1 { oct -= 1 }
                }
                newLogFreq = Pitch(swara: objs[newIdx].swara, oct: oct, raised: objs[newIdx].raised,
                                   fundamental: raga.fundamental, ratios: cur.ratios).logFreq
            } else {
                newLogFreq += dir == .up ? logAmt : -logAmt
                (newTime, newLogFreq) = snapToNeighbours(at: loc, dot: idx, traj: traj, time: newTime, logFreq: newLogFreq,
                                                         options: options, attachAcrossSilence: true,
                                                         snapToAdjacent: joined.isEmpty)
                newTime = constrainDragDotTime(at: loc, dot: idx, time: newTime, options: options)
            }
        }
        applyDragDot(at: loc, dot: idx, time: newTime, logFreq: newLogFreq, joined: joined)
        return (newTime, newLogFreq)
    }

    /// `nudgeSlope` + `alterSlope`: a tenth of an octave of log-slope per step, clamped to
    /// [0, 3] (slope 1…8). Only the sloped shapes (ids 2…5) have a slope.
    mutating func nudgeSlope(at loc: TrajectoryLocation, _ dir: NudgeDirection) throws {
        let traj = try requireTrajectory(at: loc)
        guard traj.sloped else { return }
        let logSlope = log2(traj.slope)
        let offset = (dir == .left || dir == .down) ? max(0, logSlope - 0.1) : min(3, logSlope + 0.1)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].slope = pow(2, offset)
    }

    mutating func setSlope(at loc: TrajectoryLocation, _ slope: Double) throws {
        _ = try requireTrajectory(at: loc)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].slope = slope
    }

    // MARK: - Internals

    /// `getAdjacentMeterPulse`: over every meter whose corporeal pulses span `time`, the nearest
    /// pulse strictly before (left) or after (right) it; nil when none.
    func adjacentMeterPulse(to time: Double, _ dir: NudgeDirection) -> Double? {
        let eps = 1e-6
        var result: Double? = nil
        for meter in meters {
            let corp = meter.realCorpTimes
            guard let start = corp.first, let end = corp.last, time >= start - eps, time <= end + eps else { continue }
            if dir == .right {
                if let next = corp.first(where: { $0 > time + eps }), result.map({ next < $0 }) ?? true { result = next }
            } else {
                if let prev = corp.last(where: { $0 < time - eps }), result.map({ prev > $0 }) ?? true { result = prev }
            }
        }
        return result
    }

    /// The dot that carries the trajectory's last pitch (the web's `pitches.length - 1`). A
    /// fixed shape stores one pitch here where the web stores two, so its last pitch dot is 1.
    static func lastPitchDot(_ traj: Trajectory) -> Int {
        (traj.id == 0 || traj.id == 13) && traj.pitches.count == 1 ? 1 : traj.pitches.count - 1
    }

    /// The attachment rules shared by release and nudge: across a silence, a first/last dot
    /// within both thresholds of the trajectory beyond it takes that pitch and time; next to a
    /// sounding neighbour, within the pitch threshold it takes the neighbour's first pitch.
    /// The time is only ever taken by a dot that is the trajectory's real start or end (for the
    /// krintin family the "last pitch" dot is an inner time dot: moving it past the end would
    /// leave a negative segment). Neighbours in another phrase count only for the polyphonic
    /// instruments, as the web's `findPreviousTrajectoryOnSameString` crosses phrases only for
    /// sitar and sarangi.
    private func snapToNeighbours(at loc: TrajectoryLocation, dot idx: Int, traj: Trajectory,
                                  time: Double, logFreq: Double, options: DragDotOptions,
                                  attachAcrossSilence: Bool, snapToAdjacent: Bool) -> (Double, Double) {
        var time = time, logFreq = logFreq
        let crossesPhrases = instrumentation[loc.track].isPolyphonic
        func neighbour(_ l: TrajectoryLocation?) -> TrajectoryLocation? {
            guard let l else { return nil }
            return (crossesPhrases || l.phraseIdx == loc.phraseIdx) ? l : nil
        }
        let endDot = (traj.durArray?.count ?? 1)
        if idx == 0 {
            let prevLoc = neighbour(previousLocation(onSameString: loc))
            let prev = prevLoc.flatMap { trajectory(at: $0) }
            let prevPrevLoc = neighbour(prevLoc.flatMap { previousLocation(onSameString: $0) })
            let prevPrev = prevPrevLoc.flatMap { trajectory(at: $0) }
            if attachAcrossSilence, let prevPrev, prevPrev.id != 12, let prev, prev.id == 12,
               let prevPitch = prevPrev.pitches.last, let ppl = prevPrevLoc {
                let prevEnd = absoluteStart(of: ppl) + prevPrev.durTot
                if abs(logFreq - prevPitch.logFreq) < options.pitchAttachThreshold,
                   abs(time - prevEnd) < options.timeAttachThreshold {
                    logFreq = prevPitch.logFreq
                    time = prevEnd
                }
            } else if snapToAdjacent, let prev, prev.id != 12, let p = prev.pitches.first,
                      abs(logFreq - p.logFreq) < options.pitchAttachThreshold {
                logFreq = p.logFreq
            }
        }
        if idx == Piece.lastPitchDot(traj) {
            let nextLoc = neighbour(nextLocation(onSameString: loc))
            let next = nextLoc.flatMap { trajectory(at: $0) }
            let nextNextLoc = neighbour(nextLoc.flatMap { nextLocation(onSameString: $0) })
            let nextNext = nextNextLoc.flatMap { trajectory(at: $0) }
            if attachAcrossSilence, let nextNext, nextNext.id != 12, let next, next.id == 12,
               let nextPitch = nextNext.pitches.first, let nnl = nextNextLoc {
                let nextStart = absoluteStart(of: nnl)
                if abs(logFreq - nextPitch.logFreq) < options.pitchAttachThreshold,
                   abs(nextStart - time) < options.timeAttachThreshold {
                    logFreq = nextPitch.logFreq
                    if idx == endDot { time = nextStart }
                }
            } else if snapToAdjacent, let next, next.id != 12, let p = next.pitches.first,
                      abs(logFreq - p.logFreq) < options.pitchAttachThreshold {
                logFreq = p.logFreq
            }
        }
        return (time, logFreq)
    }

    /// A joined neighbour of a dot: the trajectory beside it and whether it is joined at that
    /// trajectory's end (the dot is our first) or at its start (the dot is our last).
    struct JoinedNeighbour: Equatable { var loc: TrajectoryLocation; var atItsEnd: Bool }

    /// The sounding trajectories that meet this dot: the previous one, when the dot is the
    /// first and the previous one ends here on the same pitch; the next one, likewise for the
    /// last dot. Same string only; across a phrase division too (the line is drawn joined).
    /// A fixed note or a vibrato has one pitch for the whole note, so either of its dots moves
    /// it whole, and both of its joined neighbours follow. That carries on through it: a fixed
    /// note that follows brings its own joined neighbour on the far side along, so bend → fixed
    /// → bend stays one line when the first bend's end is dragged. It stops at a re-attack (the
    /// later trajectory of a joint has an articulation at its start: a pluck, a consonant), so
    /// a run of repeated plucked notes is not re-pitched as one, and it stays within the phrase
    /// of the dragged dot and the phrases on either side, which the live redraw covers.
    func joinedNeighbours(at loc: TrajectoryLocation, dot idx: Int) -> [JoinedNeighbour] {
        var out = directlyJoinedNeighbours(at: loc, dot: idx)
        var seen = Set([loc] + out.map(\.loc))
        var i = 0
        while i < out.count {
            let via = out[i].loc
            if let n = trajectory(at: via), n.id == 0 || n.id == 13 {
                for far in directlyJoinedNeighbours(at: via, dot: 0) where !seen.contains(far.loc) {
                    seen.insert(far.loc)
                    guard abs(far.loc.phraseIdx - loc.phraseIdx) <= 1 else { continue }
                    // The joint between `via` and `far`: the later of the two starts there.
                    let later = far.atItsEnd ? via : far.loc
                    if trajectory(at: later)?.articulations["0.00"] != nil { continue }
                    out.append(far)
                }
            }
            i += 1
        }
        return out
    }

    private func directlyJoinedNeighbours(at loc: TrajectoryLocation, dot idx: Int) -> [JoinedNeighbour] {
        guard let traj = trajectory(at: loc), traj.id != 12, !traj.pitches.isEmpty else { return [] }
        let start = absoluteStart(of: loc), end = start + traj.durTot
        let lfs = traj.logFreqs
        var out: [JoinedNeighbour] = []
        func meets(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-4 }
        let wholeNote = (traj.id == 0 || traj.id == 13) && idx <= 1
        if idx == 0 || wholeNote, let pl = previousLocation(onSameString: loc), let prev = trajectory(at: pl),
           prev.id != 12, let prevLast = prev.logFreqs.last,
           meets(absoluteStart(of: pl) + prev.durTot, start), meets(prevLast, lfs[0]) {
            out.append(JoinedNeighbour(loc: pl, atItsEnd: true))
        }
        let endDot = traj.durArray?.count ?? 1
        if (idx == endDot && idx == Piece.lastPitchDot(traj)) || wholeNote,
           let nl = nextLocation(onSameString: loc), let next = trajectory(at: nl),
           next.id != 12, let nextFirst = next.logFreqs.first,
           meets(absoluteStart(of: nl), end), let ourLast = lfs.last, meets(nextFirst, ourLast) {
            out.append(JoinedNeighbour(loc: nl, atItsEnd: false))
        }
        return out
    }

    /// Pitch (dragDotEnd) then time (dragDotMove) then krintin keys, then settle.
    private mutating func applyDragDot(at loc: TrajectoryLocation, dot idx: Int, time: Double, logFreq: Double,
                                       joined: [JoinedNeighbour] = []) {
        let t = loc.track, p = loc.phraseIdx, s = loc.stringIdx, i = loc.trajIdx
        var traj = phraseGrid[t][p].trajectoryGrid[s][i]

        // Joined neighbours take the new pitch at the shared end (a fixed note moves whole).
        for j in joined {
            let jl = j.loc
            var n = phraseGrid[jl.track][jl.phraseIdx].trajectoryGrid[jl.stringIdx][jl.trajIdx]
            guard !n.pitches.isEmpty else { continue }
            let newPitch = raga.pitchFromLogFreq(logFreq)
            if n.id == 0 || n.id == 13 {
                n.pitches = n.pitches.map { _ in newPitch }
            } else if j.atItsEnd {
                n.pitches[n.pitches.count - 1] = newPitch
            } else {
                n.pitches[0] = newPitch
            }
            phraseGrid[jl.track][jl.phraseIdx].trajectoryGrid[jl.stringIdx][jl.trajIdx] = n
        }

        let fixedLike = traj.id == 0 || traj.id == 13
        // A moving shape left with one pitch (a fixed note re-typed before re-typing gave it
        // one per dot): give it a pitch per dot, so the dot being dragged has one to move.
        if (1...6).contains(traj.id), traj.pitches.count == 1 {
            let need = (traj.id == 4 || traj.id == 5) ? 3 : 2
            traj.pitches = Array(repeating: traj.pitches[0], count: need)
        }
        if traj.logFreqs.indices.contains(idx) || (fixedLike && idx <= 1 && !traj.pitches.isEmpty) {
            // A fixed shape stores one pitch here (the web stores two copies); either dot sets it.
            let newPitch = raga.pitchFromLogFreq(logFreq)
            if traj.pitches.indices.contains(idx) { traj.pitches[idx] = newPitch }
            if fixedLike {
                if idx == 0, traj.pitches.count > 1 { traj.pitches[1] = newPitch }
                if idx == 1 { traj.pitches[0] = newPitch }
            }
        }

        let phraseStart = phraseGrid[t][p].startTime ?? 0
        let trajStart = phraseStart + (traj.startTime ?? 0)
        let da = traj.durArray ?? [1]
        var touched: [TrajectoryLocation] = [loc] + joined.map(\.loc)

        if idx > 0 && idx < da.count {
            var times = [0.0]
            var acc = 0.0
            for d in da { acc += d; times.append(acc) }
            times = times.map { $0 * traj.durTot + trajStart }
            times[idx] = time
            var newDA = (1..<times.count).map { times[$0] - times[$0 - 1] }
            let sum = newDA.reduce(0, +)
            newDA = newDA.map { $0 / sum }
            traj.durArray = newDA
        } else if idx == 0 {
            let delta = time - trajStart
            if i == 0 {
                if p > 0, phraseGrid[t][p - 1].trajectoryGrid.indices.contains(s),
                   let lastIdx = phraseGrid[t][p - 1].trajectoryGrid[s].indices.last {
                    Piece.updatePrevTraj(&phraseGrid[t][p - 1].trajectoryGrid[s][lastIdx], delta)
                    touched.append(TrajectoryLocation(track: t, phraseIdx: p - 1, stringIdx: s, trajIdx: lastIdx))
                }
                Piece.updateDurArray(&traj, delta)
                traj.durTot -= delta
                Piece.shiftChikaris(&phraseGrid[t][p].chikariGrid, by: delta)
            } else {
                Piece.updatePrevTraj(&phraseGrid[t][p].trajectoryGrid[s][i - 1], delta)
                touched.append(TrajectoryLocation(track: t, phraseIdx: p, stringIdx: s, trajIdx: i - 1))
                Piece.updateDurArray(&traj, delta)
                traj.durTot -= delta
            }
        } else if idx == da.count {
            let delta = time - (trajStart + traj.durTot)
            if i < phraseGrid[t][p].trajectoryGrid[s].count - 1 {
                Piece.updateNextTraj(&phraseGrid[t][p].trajectoryGrid[s][i + 1], delta)
                touched.append(TrajectoryLocation(track: t, phraseIdx: p, stringIdx: s, trajIdx: i + 1))
                if da.count > 1 { traj.durArray = Piece.newDurArrayZ(traj, delta) }
                traj.durTot += delta
            } else if p + 1 < phraseGrid[t].count, phraseGrid[t][p + 1].trajectoryGrid.indices.contains(s),
                      !phraseGrid[t][p + 1].trajectoryGrid[s].isEmpty {
                Piece.updateNextTraj(&phraseGrid[t][p + 1].trajectoryGrid[s][0], delta)
                touched.append(TrajectoryLocation(track: t, phraseIdx: p + 1, stringIdx: s, trajIdx: 0))
                if da.count > 1 { traj.durArray = Piece.newDurArrayZ(traj, delta) }
                traj.durTot += delta
                Piece.shiftChikaris(&phraseGrid[t][p + 1].chikariGrid, by: delta)
            }
        }
        phraseGrid[t][p].trajectoryGrid[s][i] = traj

        for tl in touched {
            phraseGrid[tl.track][tl.phraseIdx].trajectoryGrid[tl.stringIdx][tl.trajIdx].updateKrintinArticulationsIfNeeded()
        }
        settleAfterEdit(track: t)
    }

    static func updateDurArray(_ traj: inout Trajectory, _ delta: Double) {
        guard let da = traj.durArray, da.count > 1 else { return }
        let initA = da[0] * traj.durTot
        let newDur = traj.durTot - delta
        var out = da.map { $0 * traj.durTot / newDur }
        out[0] = (initA - delta) / newDur
        traj.durArray = out
    }

    static func newDurArrayZ(_ traj: Trajectory, _ delta: Double) -> [Double] {
        let da = traj.durArray ?? [1]
        let initZ = da[da.count - 1] * traj.durTot
        let newDur = traj.durTot + delta
        var out = da.map { $0 * traj.durTot / newDur }
        out[out.count - 1] = (initZ + delta) / newDur
        return out
    }

    static func updatePrevTraj(_ prev: inout Trajectory, _ delta: Double) {
        if let da = prev.durArray, da.count > 1 { prev.durArray = newDurArrayZ(prev, delta) }
        prev.durTot += delta
    }

    static func updateNextTraj(_ next: inout Trajectory, _ delta: Double) {
        if let da = next.durArray, da.count > 1 {
            let initA = da[0] * next.durTot
            let newDur = next.durTot - delta
            var out = da.map { $0 * next.durTot / newDur }
            out[0] = (initA - delta) / newDur
            next.durArray = out
        }
        next.durTot -= delta
        if let st = next.startTime { next.startTime = st + delta }
    }

    /// `updatePhraseChikaris`: a phrase whose start moved by `delta` keeps its chikaris at the
    /// same absolute time, keys rounded to 10 ms.
    static func shiftChikaris(_ grid: inout [[String: Chikari]], by delta: Double) {
        guard !grid.isEmpty else { return }
        var out: [String: Chikari] = [:]
        for (key, c) in grid[0] {
            guard let t = jsNumber(key) ?? Double(key) else { out[key] = c; continue }
            out[jsNumberString((100 * (t - delta)).rounded() / 100)] = c
        }
        grid[0] = out
    }
}
