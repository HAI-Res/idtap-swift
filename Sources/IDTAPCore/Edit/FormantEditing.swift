// FormantEditing — formants drawn by hand on a vocal track: three lanes (F1, F2, F3) of trajectories,
// drawn independently of the notes and of each other, the way pitch is drawn.
//
// A lane covers the piece from time 0 with trajectories laid end to end, as a track's notes are: the
// shapes of pitch trajectories (Fixed, the Bends, Ladle, Reverse Ladle, Simple Multiple) with formant
// frequencies for their points, and silences. Where a lane has a value, the Klatt voice sings that formant
// (times the singer's tract scale); where it is silent, the voice sings its own (VocalFormants). A track
// may also carry its own voice constants (`FileVoice`), used instead of the singer's voice preset.
//
// Kept in the file as `"formantTracks": {"<track>": {"lanes": {"F1": [...], "F2": [...], "F3": [...]},
// "voice": {...}}}` among the piece's own keys (`Piece.extra`, which readers that do not know it keep).
// A trajectory is `{"id": 1, "hz": [500, 700], "durTot": 0.4, "durArray": [...]?, "slope": 2?}`.

import Foundation
import IDTAPScore

/// One formant trajectory: a pitch trajectory's shape through formant frequencies.
public struct FormantTrajectory: Equatable, Sendable {
    /// A pitch trajectory id: 0–6 (Fixed … Simple Multiple) or 12 (silent).
    public var id: Int
    /// The points, Hz (before the voice's tract scale). Empty for a silence.
    public var hz: [Double]
    public var durTot: Double
    /// Shares of the trajectory between points, for Ladle, Reverse Ladle and Simple Multiple.
    public var durArray: [Double]?
    public var slope: Double

    public init(id: Int, hz: [Double], durTot: Double, durArray: [Double]? = nil, slope: Double = 2) {
        self.id = id; self.hz = hz; self.durTot = durTot; self.durArray = durArray; self.slope = slope
    }

    public static func silence(_ dur: Double) -> FormantTrajectory { FormantTrajectory(id: 12, hz: [], durTot: dur) }

    /// The shapes a formant can be drawn with, by pitch trajectory id.
    public static let shapes = [0, 1, 2, 3, 4, 5, 6]
    public var isSilent: Bool { id == 12 || hz.isEmpty }

    /// The number of points a shape takes (Simple Multiple: any number from 2).
    public static func pointCount(_ id: Int) -> ClosedRange<Int> {
        switch id {
        case 0: return 1...1
        case 1, 2, 3: return 2...2
        case 4, 5: return 3...3
        case 6: return 2...16
        default: return 0...0
        }
    }

    /// The point positions along the trajectory (0…1), one per handle: a Fixed trajectory has a handle at
    /// each end, both its one point.
    public var handleXs: [Double] {
        guard !isSilent else { return [] }
        switch id {
        case 0, 1, 2, 3: return [0, 1]
        default:
            let n = hz.count - 1
            let da = durArray.flatMap { $0.count == n ? $0 : nil } ?? Array(repeating: 1 / Double(max(n, 1)), count: max(n, 1))
            var xs = [0.0]
            for d in da { xs.append(min(1, xs.last! + d)) }
            return xs
        }
    }
    /// The point a handle moves.
    public func point(ofHandle h: Int) -> Int { min(h, max(hz.count - 1, 0)) }

    /// The pitch trajectory with this shape, for its curve.
    var shape: Trajectory {
        Trajectory(id: id, pitches: hz.map { Pitch(fundamental: $0) }, durTot: durTot, durArray: durArray, slope: slope)
    }

    /// Hz at x (0…1); nil for a silence.
    public func value(at x: Double) -> Double? {
        guard !isSilent else { return nil }
        let v = shape.compute(min(max(x, 0), 1))
        return v.isFinite && v > 0 ? v : nil
    }

    /// The same trajectory as another shape: points kept where they fit, added (between the ends, in log
    /// frequency) where the shape needs more.
    public func retyped(_ newId: Int) -> FormantTrajectory {
        guard !isSilent, Self.shapes.contains(newId) else { return self }
        let first = hz.first!, last = hz.last!
        var pts: [Double]
        switch newId {
        case 0: pts = [first]
        case 1, 2, 3: pts = [first, hz.count > 1 ? last : first]
        case 4, 5: pts = [first, exp((log(first) + log(last)) / 2) * (newId == 4 ? 0.85 : 1.15), hz.count > 1 ? last : first]
        default: pts = hz.count >= 2 ? hz : [first, first]
        }
        let n = pts.count - 1
        let da: [Double]? = newId == 4 || newId == 5 ? [1.0 / 3, 2.0 / 3] : (newId == 6 ? Array(repeating: 1 / Double(n), count: n) : nil)
        return FormantTrajectory(id: newId, hz: pts, durTot: durTot, durArray: da, slope: slope)
    }

    // MARK: JSON

    var json: JSONValue {
        var o: [String: JSONValue] = ["id": .number(Double(id)), "durTot": .number(durTot)]
        if !isSilent { o["hz"] = .array(hz.map { .number(($0 * 100).rounded() / 100) }) }
        if let da = durArray { o["durArray"] = .array(da.map { .number($0) }) }
        if slope != 2 { o["slope"] = .number(slope) }
        return .object(o)
    }

    init?(json: JSONValue) {
        guard let o = json.objectValue, let id = o["id"]?.doubleValue, let dur = o["durTot"]?.doubleValue,
              dur.isFinite, dur > 0 else { return nil }
        let hz = (o["hz"]?.arrayValue ?? []).compactMap(\.doubleValue).filter { $0.isFinite && $0 > 0 }
        let intId = Int(id)
        if intId == 12 || !Self.shapes.contains(intId) || !Self.pointCount(intId).contains(hz.count) {
            self = .silence(dur)
            return
        }
        let da = o["durArray"]?.arrayValue?.compactMap(\.doubleValue)
        self.init(id: intId, hz: hz, durTot: dur, durArray: da?.count == hz.count - 1 ? da : nil,
                  slope: o["slope"]?.doubleValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 2)
    }
}

/// One formant's trajectories, end to end from time 0.
public struct FormantLane: Equatable, Sendable {
    public var trajectories: [FormantTrajectory]

    public init(_ trajectories: [FormantTrajectory] = []) { self.trajectories = trajectories }

    /// The shortest a trajectory may be, seconds.
    public static let minDuration = 0.02

    /// Each trajectory's start time.
    public var starts: [Double] {
        var at = 0.0
        return trajectories.map { t in defer { at += t.durTot }; return at }
    }
    public var duration: Double { trajectories.reduce(0) { $0 + $1.durTot } }

    /// The lane with neighbouring silences joined, nothing shorter than a microsecond, and a silence to
    /// the end of `duration` if it stops short of it.
    public func normalized(duration: Double) -> FormantLane {
        var out: [FormantTrajectory] = []
        for t in trajectories where t.durTot > 1e-6 {
            if t.isSilent, let last = out.last, last.isSilent { out[out.count - 1].durTot += t.durTot }
            else { out.append(t.isSilent ? .silence(t.durTot) : t) }
        }
        let total = out.reduce(0) { $0 + $1.durTot }
        if duration > total + 1e-6 {
            if let last = out.last, last.isSilent { out[out.count - 1].durTot += duration - total } else { out.append(.silence(duration - total)) }
        }
        return FormantLane(out)
    }

    /// The trajectory sounding at t, with its index and start.
    public func locate(_ t: Double) -> (index: Int, start: Double)? {
        for (i, s) in starts.enumerated() where t >= s && t < s + trajectories[i].durTot { return (i, s) }
        return nil
    }

    /// Hz at t, or nil where the lane is silent.
    public func value(at t: Double) -> Double? {
        guard let (i, s) = locate(t) else { return nil }
        let tr = trajectories[i]
        return tr.value(at: (t - s) / tr.durTot)
    }

    /// Hz per 10 ms frame, 0 where silent.
    public func frames(count n: Int) -> [Double] {
        var out = [Double](repeating: 0, count: max(n, 0))
        for (i, s) in starts.enumerated() {
            let tr = trajectories[i]
            guard !tr.isSilent, let range = VocalPart.frames(start: s, end: s + tr.durTot, count: n) else { continue }
            let shape = tr.shape
            for k in range {
                let v = shape.compute(min(max((Double(k) / VocalPart.frameRate - s) / tr.durTot, 0), 1))
                if v.isFinite, v > 0 { out[k] = v }
            }
        }
        return out
    }

    // MARK: Editing

    /// Puts `traj` at `start`, into silence: the stretch must lie inside one silent trajectory, which is
    /// cut around it (as a note is drawn into a silence).
    public mutating func insert(_ traj: FormantTrajectory, at start: Double) throws {
        guard !traj.isSilent, traj.durTot >= Self.minDuration else { throw EditError.notEditable("too short to draw") }
        guard let (i, s) = locate(start + 1e-9), trajectories[i].isSilent else {
            throw EditError.notEditable("Draw into a silence: delete or shorten the formant trajectory there first")
        }
        let end = start + traj.durTot, silEnd = s + trajectories[i].durTot
        guard end <= silEnd + 1e-6 else { throw EditError.notEditable("It runs into the next formant trajectory: draw it shorter") }
        var parts: [FormantTrajectory] = []
        if start - s > 1e-6 { parts.append(.silence(start - s)) }
        parts.append(traj)
        if silEnd - end > 1e-6 { parts.append(.silence(silEnd - end)) }
        trajectories.replaceSubrange(i...i, with: parts)
    }

    /// Makes a trajectory silent (it is joined to silences beside it).
    public mutating func remove(at i: Int) {
        guard trajectories.indices.contains(i) else { return }
        trajectories[i] = .silence(trajectories[i].durTot)
        self = normalized(duration: 0)
    }

    public mutating func retype(at i: Int, to id: Int) {
        guard trajectories.indices.contains(i) else { return }
        trajectories[i] = trajectories[i].retyped(id)
    }

    /// Sets the Hz of the point a handle moves.
    public mutating func setHz(at i: Int, handle h: Int, _ hz: Double) {
        guard trajectories.indices.contains(i), !trajectories[i].isSilent, hz.isFinite, hz > 0 else { return }
        let p = trajectories[i].point(ofHandle: h)
        trajectories[i].hz[p] = min(max(hz, VocalFormants.hzRange.lowerBound), VocalFormants.hzRange.upperBound)
    }

    /// Moves a handle in time: an inner point along its trajectory, an end point with the neighbouring
    /// trajectory's end (which gets longer or shorter). Every trajectory keeps `minDuration`.
    public mutating func moveHandle(at i: Int, handle h: Int, to time: Double) {
        guard trajectories.indices.contains(i), time.isFinite else { return }
        let xs = trajectories[i].handleXs
        guard xs.indices.contains(h) else { return }
        let s = starts[i], d = trajectories[i].durTot, m = Self.minDuration
        if h == 0, i > 0 {
            let prevStart = starts[i - 1]
            let t = min(max(time, prevStart + m), s + d - m)
            let delta = t - s
            trajectories[i - 1].durTot += delta
            rescale(i, newDur: d - delta, keepEnd: true)
        } else if h == xs.count - 1, i + 1 < trajectories.count {
            let nextEnd = starts[i + 1] + trajectories[i + 1].durTot
            let t = min(max(time, s + m), nextEnd - m)
            let delta = t - (s + d)
            trajectories[i + 1].durTot -= delta
            rescale(i, newDur: d + delta, keepEnd: false)
        } else if h > 0, h < xs.count - 1, var da = trajectories[i].durArray, da.count == xs.count - 1 {
            // an inner point: the shares either side of it
            let lo = xs[h - 1] + 0.02, hi = xs[h + 1] - 0.02
            guard hi > lo else { return }
            let x = min(max((time - s) / d, lo), hi)
            da[h - 1] = x - xs[h - 1]
            da[h] = xs[h + 1] - x
            trajectories[i].durArray = da
        }
    }

    /// A trajectory made `newDur` long, its inner points kept at their times where they fit.
    private mutating func rescale(_ i: Int, newDur: Double, keepEnd: Bool) {
        let old = trajectories[i].durTot
        trajectories[i].durTot = newDur
        guard var da = trajectories[i].durArray, da.count >= 2 else { return }
        // the share next to the moved end takes the change
        let k = keepEnd ? 0 : da.count - 1
        let rest = da.enumerated().filter { $0.offset != k }.reduce(0) { $0 + $1.element * old }
        let span = max(newDur - rest, 0.01 * newDur)
        da = da.enumerated().map { $0.offset == k ? span : $0.element * old }
        let total = da.reduce(0, +)
        trajectories[i].durArray = da.map { $0 / total }
    }

    // MARK: JSON

    var json: JSONValue { .array(trajectories.map(\.json)) }

    init(json: JSONValue?) {
        self.init((json?.arrayValue ?? []).compactMap { FormantTrajectory(json: $0) })
    }
}

/// A vocal track's drawn formants and its own voice constants.
public struct FormantTrack: Equatable, Sendable {
    /// F1, F2, F3.
    public var lanes: [FormantLane]
    /// The voice constants for this track, used instead of the singer's preset; nil: the preset.
    public var voice: FileVoice?

    public init(lanes: [FormantLane] = [FormantLane(), FormantLane(), FormantLane()], voice: FileVoice? = nil) {
        self.lanes = (0..<3).map { lanes.indices.contains($0) ? lanes[$0] : FormantLane() }
        self.voice = voice
    }

    public var isEmpty: Bool { voice == nil && lanes.allSatisfy { $0.trajectories.allSatisfy(\.isSilent) } }

    static let laneKeys = ["F1", "F2", "F3"]

    var json: JSONValue {
        var o: [String: JSONValue] = [:]
        o["lanes"] = .object(Dictionary(uniqueKeysWithValues: zip(Self.laneKeys, lanes.map(\.json))))
        if let v = voice?.clamped {
            o["voice"] = .object(["openPhase": .number(v.openPhase), "tiltDb": .number(v.tiltDb),
                                  "tractScale": .number(v.tractScale), "bandwidthScale": .number(v.bandwidthScale)])
        }
        return .object(o)
    }

    init(json: JSONValue) {
        let lanes = json.objectValue?["lanes"]?.objectValue
        let v = json.objectValue?["voice"]?.objectValue
        let voice = v.map { o in
            FileVoice(openPhase: o["openPhase"]?.doubleValue ?? 0.7, tiltDb: o["tiltDb"]?.doubleValue ?? 0,
                      tractScale: o["tractScale"]?.doubleValue ?? 1, bandwidthScale: o["bandwidthScale"]?.doubleValue ?? 1).clamped
        }
        self.init(lanes: Self.laneKeys.map { FormantLane(json: lanes?[$0]) }, voice: voice)
    }
}

extension Piece {
    static let formantTracksKey = "formantTracks"

    /// The drawn formants and voice constants of track `t`; empty lanes when it has none.
    /// Track `t`'s drawn formants and voice constants. Each lane covers the piece (silence where nothing is
    /// drawn), so there is always a silence to draw into.
    public func formantTrack(_ t: Int) -> FormantTrack {
        var ft = extra[Self.formantTracksKey]?.objectValue?[String(t)].map { FormantTrack(json: $0) } ?? FormantTrack()
        let dur = durTot.flatMap { $0.isFinite ? $0 : nil } ?? 0
        ft.lanes = ft.lanes.map { $0.normalized(duration: dur) }
        return ft
    }

    /// Sets track `t`'s drawn formants and voice constants (an empty one is removed from the file).
    public mutating func setFormantTrack(_ t: Int, _ ft: FormantTrack) throws {
        guard instrumentation.indices.contains(t), instrumentation[t].isVocal else {
            throw EditError.notEditable("Formants are only for vocal tracks")
        }
        let dur = durTot.flatMap { $0.isFinite ? $0 : nil } ?? 0
        var ft = ft
        ft.lanes = ft.lanes.map { $0.normalized(duration: dur) }
        var all = extra[Self.formantTracksKey]?.objectValue ?? [:]
        all[String(t)] = ft.isEmpty ? nil : ft.json
        extra[Self.formantTracksKey] = all.isEmpty ? nil : .object(all)
    }

    /// The formant tracks after track `removed` is deleted: those after it move up one.
    mutating func renumberFormantTracks(removing removed: Int) {
        guard let all = extra[Self.formantTracksKey]?.objectValue else { return }
        var out: [String: JSONValue] = [:]
        for (k, v) in all {
            guard let t = Int(k), t != removed else { continue }
            out[String(t > removed ? t - 1 : t)] = v
        }
        extra[Self.formantTracksKey] = out.isEmpty ? nil : .object(out)
    }
}
