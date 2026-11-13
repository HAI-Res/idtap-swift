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
        // The new trajectory took over the start, so the syllable starting here starts on it.
        if loc.stringIdx == 0 { repointSyllableAnchor(track: loc.track, from: traj.uniqueId, to: newTraj.uniqueId) }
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

// MARK: - New trajectory from clicked points (insertNewTrajDot :6941 + newTrajEmit)

/// A clicked point: absolute time and log2 frequency.
public struct TrajectoryPoint: Equatable, Sendable {
    public var time: Double
    public var logFreq: Double
    public init(time: Double, logFreq: Double) { self.time = time; self.logFreq = logFreq }
}

/// What the TrajSelectPanel supplies alongside the clicked points.
public struct NewTrajectoryOptions: Equatable, Sendable {
    public var stringIdx = 0
    /// nil → the constructor default (2).
    public var slope: Double? = nil
    public var vibObj: VibratoObject? = nil
    /// The panel's pluck checkbox; ignored for vocal and sarangi voices, which never pluck.
    public var pluck = true
    public var dampen = false
    public var vowel: String? = nil
    public var startConsonant: String? = nil
    public var endConsonant: String? = nil
    /// Sargam magnet: every point's pitch is quantised with no offset.
    public var sargamMagnet = false
    public var minTrajDur = 0.01
    public var pitchAttachThreshold = 0.05
    public var timeAttachThreshold = 0.05
    public init() {}
}

public extension Piece {

    /// piece.ts `phraseIdxFromTime`: the phrase whose start is the last at or before `time`.
    func phraseIdxFromTime(_ time: Double, track: Int) -> Int {
        let starts = durStarts(track: track)
        return findLastIndex(starts, where: { time >= $0 })
    }

    /// Builds a trajectory of shape `id` through `points` and places it into the silence they
    /// lie in, carving the silence around it, as the web's click-to-draw flow does:
    /// points sorted by time and at least `minTrajDur` apart; the first/last point snap to the
    /// silence's edges within `timeAttachThreshold`; a first/last point close in pitch and time
    /// to the sounding neighbour takes its pitch; pitches are quantised through the raga; a
    /// sitar-like voice gets a pluck at "0.00" (unless `pluck` is off) and a dampen at "1.00"
    /// when asked. Refuses when any point lies inside a sounding trajectory, when the span
    /// leaves the silence or the phrase, or when the shape is silence. Returns the new
    /// trajectory's location.
    @discardableResult
    mutating func insertTrajectory(track: Int, points rawPoints: [TrajectoryPoint], id: Int,
                                   options: NewTrajectoryOptions = NewTrajectoryOptions()) throws -> TrajectoryLocation {
        guard phraseGrid.indices.contains(track) else { throw EditError.noSuchPhrase(track: track, phraseIdx: 0) }
        guard Piece.trajectoryIds.contains(id), id != 12 else { throw EditError.notEditable("cannot draw shape \(id)") }
        var points = rawPoints.sorted { $0.time < $1.time }
        guard points.count >= 2 else { throw EditError.notEditable("a trajectory needs at least two points") }
        for i in 1..<points.count where points[i].time - points[i - 1].time < options.minTrajDur {
            throw EditError.notEditable("points closer than minTrajDur")
        }
        let s = options.stringIdx
        let pIdx = phraseIdxFromTime(points[0].time, track: track)
        guard pIdx >= 0 else { throw EditError.notEditable("no phrase at \(points[0].time)") }
        var phrase = phraseGrid[track][pIdx]
        let phraseStart = phrase.startTime ?? 0
        guard phrase.trajectoryGrid.indices.contains(s) else { throw EditError.notEditable("no string \(s)") }
        var trajs = phrase.trajectoryGrid[s]
        guard var tIdx = phrase.trajIdxFromTime(points[0].time, stringIdx: s) else {
            throw EditError.notEditable("no trajectory at \(points[0].time)")
        }
        let eps = 1e-6
        if trajs[tIdx].id != 12 {
            let end = phraseStart + (trajs[tIdx].startTime ?? 0) + trajs[tIdx].durTot
            guard abs(points[0].time - end) < eps else {
                throw EditError.notEditable("Start time falls inside melodic trajectory, not at boundary")
            }
            tIdx += 1
            guard trajs.indices.contains(tIdx), trajs[tIdx].id == 12 else {
                throw EditError.notEditable("No silence trajectory after melodic trajectory at boundary")
            }
        }
        let silence = trajs[tIdx]
        let silenceStart = phraseStart + (silence.startTime ?? 0)
        let silenceEnd = silenceStart + silence.durTot

        // insertNewTrajDot: snap to the silence's edges, attach to the neighbours' pitches.
        if abs(points[0].time - silenceStart) < options.timeAttachThreshold { points[0].time = silenceStart }
        if abs(silenceEnd - points[points.count - 1].time) < options.timeAttachThreshold { points[points.count - 1].time = silenceEnd }
        if tIdx > 0, trajs[tIdx - 1].id != 12, let lastPitch = trajs[tIdx - 1].pitches.last {
            let prevEnd = phraseStart + (trajs[tIdx - 1].startTime ?? 0) + trajs[tIdx - 1].durTot
            if abs(lastPitch.logFreq - points[0].logFreq) < options.pitchAttachThreshold,
               abs(points[0].time - prevEnd) < options.timeAttachThreshold {
                points[0].logFreq = lastPitch.logFreq
            }
        }
        if tIdx + 1 < trajs.count, trajs[tIdx + 1].id != 12, let firstPitch = trajs[tIdx + 1].pitches.first {
            let last = points.count - 1
            if abs(firstPitch.logFreq - points[last].logFreq) < options.pitchAttachThreshold,
               abs(silenceEnd - points[last].time) < options.timeAttachThreshold {
                points[last].logFreq = firstPitch.logFreq
            }
        }
        if options.sargamMagnet {
            for i in points.indices {
                var p = raga.pitchFromLogFreq(points[i].logFreq)
                p.logOffset = 0
                points[i].logFreq = p.logFreq
            }
        }

        // newTrajEmit: the trajectory itself.
        let instrument = instrumentation[track]
        let pitches = points.map { raga.pitchFromLogFreq($0.logFreq) }
        let times = points.map(\.time)
        let durTot = times[times.count - 1] - times[0]
        var durArray: [Double]? = (1..<times.count).map { (times[$0] - times[$0 - 1]) / durTot }
        if let expected = Piece.segmentCount(forId: id, pitchCount: pitches.count), durArray!.count != expected {
            durArray = nil   // the shape's own default (see HANDOFF)
        }
        var articulations: [String: Articulation] = [:]
        let plucks = !(instrument.isVocal || ScoreBuilder.voice(for: instrument) == .sarangi) && options.pluck
        if plucks { articulations["0.00"] = Articulation(name: "pluck", stroke: "d", strokeNickname: "da") }
        if !instrument.isVocal && options.dampen { articulations["1.00"] = Articulation(name: "dampen") }
        let newTraj = Trajectory(id: id, pitches: pitches, durTot: durTot, durArray: durArray,
                                 slope: options.slope, articulations: articulations,
                                 vibObj: options.vibObj, instrumentation: instrument,
                                 vowel: options.vowel, startConsonant: options.startConsonant,
                                 endConsonant: options.endConsonant)

        // Carve the silence(s) the span covers.
        let endTime = times[times.count - 1]
        let endPhraseTime = endTime - phraseStart
        let tiny = 1e-10
        var endTIdx = tIdx
        var found = false
        for i in tIdx..<trajs.count {
            let tEnd = (trajs[i].startTime ?? 0) + trajs[i].durTot
            if endPhraseTime <= tEnd + tiny { endTIdx = i; found = true; break }
        }
        guard found else { throw EditError.notEditable("the trajectory would leave the phrase") }
        for i in tIdx...endTIdx where trajs[i].id != 12 {
            throw EditError.notEditable("Cannot insert trajectory: non-silence trajectory at index \(i)")
        }
        let endSilence = trajs[endTIdx]
        let endSilenceStart = phraseStart + (endSilence.startTime ?? 0)
        let firstDur = times[0] - silenceStart
        let lastDur = (endSilenceStart + endSilence.durTot) - endTime
        guard firstDur >= -tiny, lastDur >= -tiny else { throw EditError.notEditable("negative silence") }
        var toInsert: [Trajectory] = []
        if firstDur > tiny {
            toInsert.append(Trajectory(id: 12, pitches: [], durTot: firstDur, fundID12: raga.fundamental, instrumentation: instrument))
        }
        toInsert.append(newTraj)
        if lastDur > tiny {
            toInsert.append(Trajectory(id: 12, pitches: [], durTot: lastDur, fundID12: raga.fundamental, instrumentation: instrument))
        }
        trajs.replaceSubrange(tIdx...endTIdx, with: toInsert)
        phrase.trajectoryGrid[s] = trajs
        phraseGrid[track][pIdx] = phrase
        // On a phrase that carries the tier, the panel's vowel and consonants become the new
        // trajectory's syllable wherever the legacy model would start one there (PROP-8).
        if s == 0 { adoptNewTrajectories(track: track, uids: [newTraj.uniqueId], source: "human") }
        settleAfterEdit(track: track)
        return location(ofTrajectory: newTraj.uniqueId)!
    }
}
