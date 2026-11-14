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
        // Give the new shape the pitches it draws with: a ladle / reverse ladle needs three
        // (start, middle, end), so a two-pitch bend gains a middle one halfway between its ends
        // (with two it drew flat and its middle dot moved nothing); a simple bend needs two, so
        // a longer chain keeps its first and last.
        var p = retyped.pitches
        // A fixed note (or vibrato) stores one pitch for both of its dots; a shape that moves
        // between pitches needs one per dot, or its later dots have nothing to move.
        if (1...6).contains(id), p.count == 1 {
            p = [p[0], p[0]]
            retyped.pitches = p
        }
        if (id == 4 || id == 5), p.count == 2 {
            let mid = (log2(p[0].frequency) + log2(p[1].frequency)) / 2
            retyped.pitches = [p[0], raga.pitchFromLogFreq(mid), p[1]]
        } else if (1...3).contains(id), p.count > 2 {
            retyped.pitches = [p[0], p[p.count - 1]]
        }
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = retyped
        // A new silence next to an old one is one silence (the loader would merge them anyway).
        if id == 12 { phraseGrid[loc.track][loc.phraseIdx].consolidateSilentTrajs() }
        settleAfterEdit(track: loc.track)
    }

    /// Krintin, Krintin Slide, Krintin Slide Hammer, Dense Krintin Slide Hammer and Slide (ids
    /// 7–11): shapes defined by their implied hammer-ons and slides, which a chain of bends would
    /// keep at the wrong places. "Divide into Simple Multiple" is not offered for them.
    static func isArticulatedSitarShape(_ id: Int) -> Bool { (7...11).contains(id) }

    /// Turns a trajectory into a "Bend: Simple Multiple" (id 6) of `parts` equal segments that
    /// follows its current curve: the pitch at each division is sampled from the curve, so the
    /// trajectory looks the same but has a dot at every division to drag. Ends, duration,
    /// phonemes and identity are kept.
    mutating func divideIntoSimpleMultiple(at loc: TrajectoryLocation, parts: Int) throws {
        let traj = try requireTrajectory(at: loc)
        guard parts >= 2 else { throw EditError.notEditable("divide into at least 2 parts") }
        guard traj.id != 12, !traj.pitches.isEmpty else { throw EditError.notEditable("a silence has no curve to divide") }
        guard !Self.isArticulatedSitarShape(traj.id) else {
            throw EditError.notEditable("a krintin or slide is made of its hammer-ons and slides; it can't become a chain of bends")
        }
        let lfs = (0...parts).map { traj.compute(Double($0) / Double(parts), logScale: true) }
        guard var obj = traj.toJSON().objectValue else { return }
        obj["id"] = .number(6)
        obj["durArray"] = .array(Array(repeating: .number(1 / Double(parts)), count: parts))
        let instrument = instrumentation.indices.contains(loc.track) ? instrumentation[loc.track] : nil
        var divided = Trajectory.fromJSON(.object(obj), ratios: raga.stratifiedRatios, fundamental: raga.fundamental,
                                          instrument: instrument)
        divided.instrumentation = traj.instrumentation
        // The ends keep their exact pitches (so the neighbours still meet them); the inner
        // divisions take the curve's.
        var pitches = lfs.map { raga.pitchFromLogFreq($0) }
        pitches[0] = traj.pitches[0]
        pitches[parts] = traj.pitches[traj.pitches.count - 1]
        divided.pitches = pitches
        divided.durArray = Array(repeating: 1 / Double(parts), count: parts)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx] = divided
        settleAfterEdit(track: loc.track)
    }

    /// Split a Simple Multiple (a chain of bends, id 6) into one simple bend (id 1) per
    /// segment, each its own trajectory with its own dots, in place. Each part runs between
    /// two of the chain's pitches over that segment's share of the time, so the curve is
    /// unchanged. The vowel goes to every part; the starting consonant and the articulations
    /// at the start (pluck) go to the first, the ending ones (dampen) to the last; any other
    /// articulation goes to the part it falls in. Returns the new trajectories' ids.
    @discardableResult
    mutating func splitIntoSeparateBends(at loc: TrajectoryLocation) throws -> [String] {
        let traj = try requireTrajectory(at: loc)
        guard traj.id == 6 else { throw EditError.notEditable("only a Simple Multiple can be split into bends") }
        let n = traj.pitches.count - 1
        guard n >= 2 else { throw EditError.notEditable("a Simple Multiple of one segment is already a bend") }
        var da = traj.durArray ?? Array(repeating: 1 / Double(n), count: n)
        if da.count != n { da = Array(repeating: 1 / Double(n), count: n) }
        let sum = da.reduce(0, +)
        da = da.map { $0 / sum }
        let starts = getStarts(da)
        var arts = Array(repeating: [String: Articulation](), count: n)
        for (key, art) in traj.articulations {
            guard let x = Double(key) else { arts[0][key] = art; continue }
            if x >= 1 - 1e-9 { arts[n - 1]["1.00"] = art; continue }
            let part = max(0, min(n - 1, findLastIndex(starts, where: { x >= $0 - 1e-9 })))
            let local = (x - starts[part]) / da[part]
            arts[part][String(format: "%.2f", local)] = art
        }
        let parts: [Trajectory] = (0..<n).map { i in
            var t = Trajectory(id: 1, pitches: [traj.pitches[i], traj.pitches[i + 1]], durTot: traj.durTot * da[i],
                               durArray: [1], articulations: arts[i], instrumentation: traj.instrumentation,
                               vowel: traj.vowel, vowelIpa: traj.vowelIpa, vowelHindi: traj.vowelHindi,
                               vowelEngTrans: traj.vowelEngTrans,
                               // The first part keeps the original's identity, so a syllable
                               // anchored on it stays anchored (PROP-8).
                               uniqueId: i == 0 ? traj.uniqueId : nil)
            if i == 0 {
                t.startConsonant = traj.startConsonant
                t.startConsonantHindi = traj.startConsonantHindi
                t.startConsonantIpa = traj.startConsonantIpa
                t.startConsonantEngTrans = traj.startConsonantEngTrans
            }
            if i == n - 1 {
                t.endConsonant = traj.endConsonant
                t.endConsonantHindi = traj.endConsonantHindi
                t.endConsonantIpa = traj.endConsonantIpa
                t.endConsonantEngTrans = traj.endConsonantEngTrans
            }
            return t
        }
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx].replaceSubrange(loc.trajIdx...loc.trajIdx, with: parts)
        settleAfterEdit(track: loc.track)
        return parts.map(\.uniqueId)
    }

    /// The vibrato parameters (alterVibObj).
    mutating func setVibrato(at loc: TrajectoryLocation, _ vibObj: VibratoObject) throws {
        _ = try requireTrajectory(at: loc)
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].vibObj = vibObj
    }

    /// pluckBoolEmit: a pluck at the start of the trajectory, or none. Turning it on leaves
    /// whatever articulation is already at the start (as the web does); turning it off removes
    /// only a pluck, never a consonant or a hammer-on/off or slide.
    mutating func setPluck(at loc: TrajectoryLocation, _ pluck: Bool) throws {
        _ = try requireTrajectory(at: loc)
        let arts = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations
        if pluck, let other = arts["0.00"], other.name != "pluck" {
            throw EditError.notEditable("it starts with a \(other.name), not a pluck")
        }
        if pluck {
            if arts["0.00"] == nil {
                phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations["0.00"] =
                    Articulation(name: "pluck", stroke: "d", strokeNickname: "da")
            }
        } else if arts["0.00"]?.name == "pluck" {
            phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].articulations.removeValue(forKey: "0.00")
        }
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
