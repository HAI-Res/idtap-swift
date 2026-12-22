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
    /// Fitted to the voice's own formants (FormantFit), not drawn: shown and edited like a drawn one, but
    /// not kept in the file unless it is edited (then it is drawn). Not part of the JSON.
    public var fromVoice = false

    public init(id: Int, hz: [Double], durTot: Double, durArray: [Double]? = nil, slope: Double = 2, fromVoice: Bool = false) {
        self.id = id; self.hz = hz; self.durTot = durTot; self.durArray = durArray; self.slope = slope
        self.fromVoice = fromVoice
    }

    /// The sloped part of a sloped shape, as for pitch: its two points and whether it eases out (Sloped
    /// Start, Ladle) or in (Sloped End, Reverse Ladle).
    public var slopeSegment: (points: (Int, Int), easesOut: Bool)? {
        switch id {
        case 2 where hz.count >= 2: return ((0, 1), true)
        case 3 where hz.count >= 2: return ((0, 1), false)
        case 4 where hz.count >= 3: return ((0, 1), true)
        case 5 where hz.count >= 3: return ((1, 2), false)
        default: return nil
        }
    }

    /// The slope that puts the sloped part's middle at `hz` (0.1–10), as the pitch editor's slope dot.
    public func slope(puttingMiddleAt hz: Double) -> Double? {
        guard let seg = slopeSegment else { return nil }
        let a = log2(self.hz[seg.points.0]), b = log2(self.hz[seg.points.1])
        guard abs(b - a) > 1e-6 else { return nil }
        let f = min(max((log2(hz) - a) / (b - a), 0.001), 0.999)
        let s = seg.easesOut ? log(1 - f) / log(0.5) : log(f) / log(0.5)
        return min(max(s, 0.1), 10)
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

    /// How near in time (seconds) a drawn trajectory's end must be to a sounding neighbour to attach to it.
    public static let attachTime = 0.05

    /// Puts `traj` at `start` into silence, as `insert`, but an end within `attach` seconds of a sounding
    /// neighbour moves onto it and takes its frequency: a sequence's trajectories meet end to start.
    public mutating func insert(_ traj: FormantTrajectory, at start: Double, attach: Double) throws {
        guard let (i, s) = locate(start + 1e-9), trajectories[i].isSilent else {
            throw EditError.notEditable("Draw into a silence: delete or shorten the formant trajectory there first")
        }
        var tr = traj, st = start
        let silEnd = s + trajectories[i].durTot
        let prev = i > 0 && !trajectories[i - 1].isSilent ? trajectories[i - 1].hz.last : nil
        let next = i + 1 < trajectories.count && !trajectories[i + 1].isSilent ? trajectories[i + 1].hz.first : nil
        if let prev, st - s <= attach {
            tr.durTot += st - s; st = s
            tr.hz[0] = prev
        }
        if let next, silEnd - (st + tr.durTot) <= attach {
            tr.durTot = silEnd - st
            if tr.id == 0, abs(log(next / tr.hz[0])) > 1e-6 { tr = FormantTrajectory(id: 1, hz: [tr.hz[0], next], durTot: tr.durTot) }
            else if tr.id != 0 { tr.hz[tr.hz.count - 1] = next }
        }
        try insert(tr, at: st)
    }

    /// Makes a trajectory silent (it is joined to silences beside it).
    public mutating func remove(at i: Int) {
        guard trajectories.indices.contains(i) else { return }
        trajectories[i] = .silence(trajectories[i].durTot)
        self = normalized(duration: 0)
    }

    public mutating func retype(at i: Int, to id: Int) {
        guard trajectories.indices.contains(i), !trajectories[i].isSilent else { return }
        trajectories[i] = trajectories[i].retyped(id)
        rejoin(i)
    }

    /// Sets the Hz of the point a handle moves. A sounding neighbour that meets it there moves with it
    /// (a sequence stays joined, end to start).
    public mutating func setHz(at i: Int, handle h: Int, _ hz: Double, range: ClosedRange<Double> = VocalFormants.hzRange) {
        guard trajectories.indices.contains(i), !trajectories[i].isSilent, hz.isFinite, hz > 0 else { return }
        let p = trajectories[i].point(ofHandle: h)
        trajectories[i].hz[p] = min(max(hz, range.lowerBound), range.upperBound)
        trajectories[i].fromVoice = false
        rejoin(i)
    }

    /// The neighbours of trajectory i meet it: the one before ends on its first point, the one after
    /// starts on its last. A neighbour that changes is drawn from then on.
    mutating func rejoin(_ i: Int) {
        guard trajectories.indices.contains(i), let first = trajectories[i].hz.first, let last = trajectories[i].hz.last else { return }
        func set(_ j: Int, end: Bool, _ v: Double) {
            guard trajectories.indices.contains(j), !trajectories[j].isSilent else { return }
            var t = trajectories[j]
            let k = end ? t.hz.count - 1 : 0
            guard abs(t.hz[k] - v) > 1e-9 else { return }
            if t.id == 0 { t = FormantTrajectory(id: 1, hz: end ? [t.hz[0], v] : [v, t.hz[0]], durTot: t.durTot) }
            else { t.hz[k] = v }
            t.fromVoice = false
            trajectories[j] = t
        }
        set(i - 1, end: true, first)
        set(i + 1, end: false, last)
    }

    /// Sets a sloped shape's slope.
    public mutating func setSlope(at i: Int, _ slope: Double) {
        guard trajectories.indices.contains(i), trajectories[i].slopeSegment != nil, slope.isFinite else { return }
        trajectories[i].slope = min(max(slope, 0.1), 10)
        trajectories[i].fromVoice = false
    }

    /// Cuts trajectory i in two at time t, the halves meeting on its curve there: a Fixed one into two
    /// Fixed, a Simple Multiple at its points, the others into two simple bends. Returns the second half's
    /// index, or nil when either half would be shorter than `minDuration`.
    @discardableResult
    public mutating func cut(at i: Int, time t: Double, minimum: Double = minDuration) -> Int? {
        guard trajectories.indices.contains(i), !trajectories[i].isSilent else { return nil }
        let tr = trajectories[i], s = starts[i]
        let d1 = t - s, d2 = tr.durTot - d1
        guard d1 >= minimum, d2 >= minimum, let mid = tr.value(at: d1 / tr.durTot) else { return nil }
        var a: FormantTrajectory, b: FormantTrajectory
        if tr.id == 0 {
            a = FormantTrajectory(id: 0, hz: tr.hz, durTot: d1); b = FormantTrajectory(id: 0, hz: tr.hz, durTot: d2)
        } else if tr.id == 6 {
            let xs = tr.handleXs, x = d1 / tr.durTot
            let before = zip(xs, tr.hz).filter { $0.0 < x - 1e-9 }, after = zip(xs, tr.hz).filter { $0.0 > x + 1e-9 }
            func part(_ pts: [(Double, Double)], _ x0: Double, _ x1: Double) -> FormantTrajectory {
                let span = x1 - x0, ts = pts.map { ($0.0 - x0) / span }
                let da = zip(ts.dropFirst(), ts).map { $0 - $1 }
                return pts.count == 2 ? FormantTrajectory(id: 1, hz: pts.map(\.1), durTot: span * tr.durTot)
                    : FormantTrajectory(id: 6, hz: pts.map(\.1), durTot: span * tr.durTot, durArray: da)
            }
            a = part(before + [(x, mid)], 0, x); b = part([(x, mid)] + after, x, 1)
        } else {
            a = FormantTrajectory(id: 1, hz: [tr.hz.first!, mid], durTot: d1)
            b = FormantTrajectory(id: 1, hz: [mid, tr.hz.last!], durTot: d2)
        }
        trajectories.replaceSubrange(i...i, with: [a, b])
        return i + 1
    }

    /// One arrow-key step for a point, as for pitch: 10 ms in time, or 1% in frequency (×5 with ⌥).
    public mutating func nudge(at i: Int, handle h: Int, dt: Int = 0, dHz: Int = 0, big: Bool = false,
                               range: ClosedRange<Double> = VocalFormants.hzRange) {
        guard trajectories.indices.contains(i), !trajectories[i].isSilent else { return }
        let m = big ? 5.0 : 1.0
        if dHz != 0 {
            let p = trajectories[i].point(ofHandle: h)
            setHz(at: i, handle: h, trajectories[i].hz[p] * pow(2, Double(dHz) * 0.0144 * m), range: range)
        }
        if dt != 0 {
            let xs = trajectories[i].handleXs
            guard xs.indices.contains(h) else { return }
            moveHandle(at: i, handle: h, to: starts[i] + xs[h] * trajectories[i].durTot + Double(dt) * 0.01 * m)
        }
    }

    // MARK: Points shared in time

    /// Two times closer than this are the same point.
    public static let sameTime = 1e-4

    /// The times of the lane's points (every handle of every sounding trajectory), in order.
    public var pointTimes: [Double] {
        var out: [Double] = []
        for (i, s) in starts.enumerated() where !trajectories[i].isSilent {
            for x in trajectories[i].handleXs { out.append(s + x * trajectories[i].durTot) }
        }
        return Self.merged(out)
    }

    /// Sorted, with times closer than `sameTime` made one.
    public static func merged(_ times: [Double]) -> [Double] {
        var out: [Double] = []
        for t in times.sorted() where out.last.map({ t - $0 > sameTime }) ?? true { out.append(t) }
        return out
    }

    /// The handle at time t (an end shared by two sounding trajectories: the earlier one's), or nil.
    public func handle(at t: Double) -> (index: Int, handle: Int)? {
        for (i, s) in starts.enumerated() where !trajectories[i].isSilent {
            let tr = trajectories[i]
            if t < s - Self.sameTime || t > s + tr.durTot + Self.sameTime { continue }
            for (h, x) in tr.handleXs.enumerated() where abs(s + x * tr.durTot - t) <= Self.sameTime { return (i, h) }
        }
        return nil
    }

    /// Where `moveHandle` can take a handle (each trajectory kept at least `minDuration`), or nil when it
    /// cannot move.
    public func handleRange(at i: Int, handle h: Int) -> ClosedRange<Double>? {
        guard trajectories.indices.contains(i) else { return nil }
        let xs = trajectories[i].handleXs
        guard xs.indices.contains(h) else { return nil }
        let s = starts[i], d = trajectories[i].durTot, m = Self.minDuration
        if h == 0 {
            guard i > 0 else { return nil }
            let lo = starts[i - 1] + m, hi = s + d - m
            return lo <= hi ? lo...hi : nil
        }
        if h == xs.count - 1 {
            guard i + 1 < trajectories.count else { return nil }
            let lo = s + m, hi = starts[i + 1] + trajectories[i + 1].durTot - m
            return lo <= hi ? lo...hi : nil
        }
        guard trajectories[i].durArray?.count == xs.count - 1 else { return nil }
        let lo = s + (xs[h - 1] + 0.02) * d, hi = s + (xs[h + 1] - 0.02) * d
        return lo <= hi ? lo...hi : nil
    }

    /// The lane with a point at each of `times` that falls inside a sounding trajectory: those without one
    /// there are cut (as `cut`, at any length), each half keeping whether it is the voice's own.
    public func split(at times: [Double]) -> FormantLane {
        var l = self
        for t in times {
            guard let (i, s) = l.locate(t), !l.trajectories[i].isSilent, t - s > Self.sameTime,
                  s + l.trajectories[i].durTot - t > Self.sameTime, l.handle(at: t) == nil else { continue }
            let voice = l.trajectories[i].fromVoice
            if let j = l.cut(at: i, time: t, minimum: Self.sameTime) {
                l.trajectories[i].fromVoice = voice; l.trajectories[j].fromVoice = voice
            }
        }
        return l
    }

    // MARK: The voice's own formants

    /// The lane with each silence filled with trajectories fitted to the voice's own formant there (`voice`:
    /// Hz per 10 ms frame, 0 where it does not sing), marked `fromVoice`. A fitted run that meets a
    /// trajectory starts or ends on its point, so the line stays joined.
    /// `breaks`: times where a fitted trajectory must end (the notes' boundaries), so each note has its own.
    public func filled(withVoice voice: [Double], breaks: [Double] = [], tolerance: Double = FormantFit.tolerance) -> FormantLane {
        var out: [FormantTrajectory] = []
        let st = starts
        for (i, tr) in trajectories.enumerated() {
            guard tr.isSilent else { out.append(tr); continue }
            let prev = i > 0 && !trajectories[i - 1].isSilent ? trajectories[i - 1].hz.last : nil
            let next = i + 1 < trajectories.count && !trajectories[i + 1].isSilent ? trajectories[i + 1].hz.first : nil
            out += FormantFit.fit(voice, from: st[i], to: st[i] + tr.durTot, startHz: prev, endHz: next, breaks: breaks, tolerance: tolerance)
        }
        return FormantLane(out)
    }

    /// What is kept in the file: the drawn trajectories, and fitted ones a drawn neighbour pulled away from
    /// the voice's own formant (`voice`, Hz per frame) by more than the fit's tolerance where they meet it
    /// (kept, the voice sings what is shown). The rest is silence: the voice's own. Without `voice`, every
    /// fitted one touching a drawn one is kept.
    public func drawnOnly(voice: [Double]? = nil, tolerance: Double = FormantFit.tolerance) -> FormantLane {
        let t = trajectories, st = starts
        func drawn(_ j: Int) -> Bool { t.indices.contains(j) && !t[j].isSilent && !t[j].fromVoice }
        func pulled(_ hz: Double, at time: Double) -> Bool {
            guard let voice else { return true }
            let k = min(max(Int((time * VocalPart.frameRate).rounded()), 0), voice.count - 1)
            guard voice.indices.contains(k), voice[k] > 0 else { return true }
            return abs(log(hz / voice[k])) > log(1 + tolerance)
        }
        let kept = t.enumerated().map { j, tr -> FormantTrajectory in
            guard tr.fromVoice else { return tr }
            if (drawn(j - 1) && pulled(tr.hz.first!, at: st[j])) || (drawn(j + 1) && pulled(tr.hz.last!, at: st[j] + tr.durTot)) {
                var d = tr; d.fromVoice = false; return d
            }
            return .silence(tr.durTot)
        }
        return FormantLane(kept).normalized(duration: 0)
    }

    /// Moves a handle in time: an inner point along its trajectory, an end point with the neighbouring
    /// trajectory's end (which gets longer or shorter). Every trajectory keeps `minDuration`.
    public mutating func moveHandle(at i: Int, handle h: Int, to time: Double) {
        guard trajectories.indices.contains(i), time.isFinite else { return }
        let xs = trajectories[i].handleXs
        guard xs.indices.contains(h) else { return }
        let s = starts[i], d = trajectories[i].durTot, m = Self.minDuration
        trajectories[i].fromVoice = false
        if h == 0, i > 0 { trajectories[i - 1].fromVoice = false }
        if h == xs.count - 1, i + 1 < trajectories.count { trajectories[i + 1].fromVoice = false }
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

    /// The JSON of a consonant lane: its values as the file has them (FormantTrack.value(fromInternal:)).
    func json(consonant c: Int) -> JSONValue {
        .array(trajectories.map { t in
            var t = t
            t.hz = t.hz.map { FormantTrack.value(fromInternal: $0, consonant: c) }
            guard var o = t.json.objectValue else { return t.json }
            if !t.isSilent { o["hz"] = .array(t.hz.map { .number(($0 * 1000).rounded() / 1000) }) }
            return .object(o)
        })
    }

    init(json: JSONValue?, consonant c: Int) {
        self.init((json?.arrayValue ?? []).compactMap { j -> FormantTrajectory? in
            guard var o = j.objectValue else { return nil }
            if let hz = o["hz"]?.arrayValue {
                o["hz"] = .array(hz.compactMap(\.doubleValue).filter(\.isFinite).map { .number(FormantTrack.internalValue($0, consonant: c)) })
            }
            return FormantTrajectory(json: .object(o))
        })
    }
}

/// A vocal track's drawn formants and its own voice constants.
public struct FormantTrack: Equatable, Sendable {
    /// F1, F2, F3.
    public var lanes: [FormantLane]
    /// The voice constants for this track, used instead of the singer's preset; nil: the preset.
    public var voice: FileVoice?
    /// The consonant lanes, by `consonantKeys`: voicing (AV), nasality (NC), noise level (AF), noise centre
    /// (FC, Hz) and noise spread (SP). Not tied to F1–F3's points. A lane's points are held as
    /// `internalValue` (so the pitch shapes' log interpolation is linear in a 0–1 value); silence: the
    /// voice's own.
    public var consonant: [FormantLane]
    /// Bursts, closures and voice-onset delays, by time.
    public var events: [VocalEvent]

    public init(lanes: [FormantLane] = [FormantLane(), FormantLane(), FormantLane()], voice: FileVoice? = nil,
                consonant: [FormantLane] = [], events: [VocalEvent] = []) {
        self.lanes = (0..<3).map { lanes.indices.contains($0) ? lanes[$0] : FormantLane() }
        self.voice = voice
        self.consonant = Self.consonantKeys.indices.map { consonant.indices.contains($0) ? consonant[$0] : FormantLane() }
        self.events = events.sorted { $0.t < $1.t }
    }

    public var isEmpty: Bool {
        voice == nil && events.isEmpty && (lanes + consonant).allSatisfy { $0.trajectories.allSatisfy(\.isSilent) }
    }

    // MARK: Consonant lanes

    public static let consonantKeys = ["AV", "NC", "AF", "FC", "SP"]
    public static let av = 0, nc = 1, af = 2, fc = 3, sp = 4
    /// FC's range, Hz (the voice's noise bands span 200 Hz–16 kHz).
    public static let fcRange = 200.0...16_000.0

    /// A consonant lane's value (0–1, or Hz for FC) from a point as held.
    public static func value(fromInternal x: Double, consonant c: Int) -> Double {
        c == fc ? min(max(x, fcRange.lowerBound), fcRange.upperBound) : min(max(log2(max(x, 1e-9)), 0), 1)
    }
    /// A point as held from a consonant lane's value.
    public static func internalValue(_ v: Double, consonant c: Int) -> Double {
        c == fc ? min(max(v, fcRange.lowerBound), fcRange.upperBound) : exp2(min(max(v, 0), 1))
    }
    /// The range of a consonant lane's points as held.
    public static func internalRange(consonant c: Int) -> ClosedRange<Double> { c == fc ? fcRange : 1.0...2.0 }

    // MARK: The lanes as shown, their points shared in time

    /// The lanes as the panel shows them: the drawn trajectories, each lane cut where another has a point
    /// (so the three share their points' times), and the voice's own formants (`voice`: F1–F3, Hz per 10 ms
    /// frame, 0 where it does not sing) fitted into trajectories wherever a lane has nothing drawn, marked
    /// `fromVoice`. Where no lane is drawn the three are fitted together, cut at the same times (and at
    /// `breaks`, the notes' boundaries); where another lane is drawn, a fitted lane has a point at each of
    /// its points and none between. Fitted runs meet the trajectories beside them.
    public func shown(voice: [[Double]]?, breaks: [Double] = [], tolerance: Double = FormantFit.tolerance) -> [FormantLane] {
        let points = FormantLane.merged(lanes.flatMap(\.pointTimes))
        let drawn = lanes.map { $0.split(at: points) }
        guard let voice, voice.count >= 3 else { return drawn }
        let dur = drawn.map(\.duration).max() ?? 0
        let bounds = FormantLane.merged([0, dur] + points.filter { $0 > 0 && $0 < dur })
        var out = [[FormantTrajectory]](repeating: [], count: 3)
        var upTo = [Double](repeating: 0, count: 3)
        var lastHz = [Double?](repeating: nil, count: 3)
        // the Hz a drawn trajectory of lane q starts on at time t, if one does
        func drawnStart(_ q: Int, _ t: Double) -> Double? {
            guard let (i, s) = drawn[q].locate(t + FormantLane.sameTime / 2), abs(s - t) <= FormantLane.sameTime else { return nil }
            let tr = drawn[q].trajectories[i]
            return tr.isSilent ? nil : tr.hz.first
        }
        for (a, b) in zip(bounds, bounds.dropFirst()) where b - a > 1e-9 {
            var free: [Int] = []
            for q in 0..<3 {
                if upTo[q] >= b - FormantLane.sameTime { continue }   // a drawn trajectory already covers it
                if let (i, s) = drawn[q].locate((a + b) / 2), !drawn[q].trajectories[i].isSilent {
                    let tr = drawn[q].trajectories[i]
                    out[q].append(tr)
                    upTo[q] = s + tr.durTot
                    lastHz[q] = tr.hz.last
                } else {
                    free.append(q)
                }
            }
            guard !free.isEmpty else { continue }
            let ends = free.map { drawnStart($0, b) }
            let begins = free.map { lastHz[$0] }
            var pieces: [[FormantTrajectory]]
            if free.count < 3 || b - a < 2 * FormantLane.minDuration {
                pieces = free.indices.map { [FormantFit.span(voice[free[$0]], from: a, to: b, startHz: begins[$0], endHz: ends[$0])] }
            } else {
                pieces = FormantFit.fit(free.map { voice[$0] }, from: a, to: b, startHz: begins, endHz: ends,
                                        breaks: breaks, tolerance: tolerance)
            }
            for (n, q) in free.enumerated() {
                out[q] += pieces[n]
                upTo[q] = b
                lastHz[q] = pieces[n].last.flatMap { $0.isSilent ? nil : $0.hz.last }
            }
        }
        return out.map { FormantLane($0).normalized(duration: 0) }
    }

    /// What is kept of lanes as shown (`shown`): each lane's drawn trajectories and the fitted ones a drawn
    /// one pulled from the voice (`FormantLane.drawnOnly`), after the voice's own is fitted again around them.
    public static func kept(_ shown: [FormantLane], voice: [[Double]]?, breaks: [Double] = []) -> [FormantLane] {
        func only(_ ls: [FormantLane]) -> [FormantLane] {
            ls.enumerated().map { q, l in l.drawnOnly(voice: voice.flatMap { $0.indices.contains(q) ? $0[q] : nil }) }
        }
        let first = only(shown)
        guard voice != nil else { return first }
        return only(FormantTrack(lanes: first).shown(voice: voice, breaks: breaks))
    }

    /// Moves the point at time `t` in every lane that has one there to `time`, kept where no lane's
    /// trajectory gets shorter than `minDuration`; returns where it went. Lane `edited` is the one dragged:
    /// in the others a trajectory of the voice's own stays the voice's own (it is fitted again there).
    @discardableResult
    public static func movePoint(_ lanes: inout [FormantLane], at t: Double, to time: Double, edited: Int) -> Double {
        let found = lanes.map { $0.handle(at: t) }
        var lo = -Double.infinity, hi = Double.infinity
        for (q, f) in found.enumerated() {
            guard let (i, h) = f else { continue }
            guard let r = lanes[q].handleRange(at: i, handle: h) else { return t }
            lo = max(lo, r.lowerBound); hi = min(hi, r.upperBound)
        }
        guard lo <= hi else { return t }
        let to = min(max(time, lo), hi)
        for (q, f) in found.enumerated() {
            guard let (i, h) = f else { continue }
            let voice = lanes[q].trajectories.map(\.fromVoice)
            lanes[q].moveHandle(at: i, handle: h, to: to)
            if q != edited { for j in voice.indices where voice[j] { lanes[q].trajectories[j].fromVoice = true } }
        }
        return to
    }

    static let laneKeys = ["F1", "F2", "F3"]

    var json: JSONValue {
        var o: [String: JSONValue] = [:]
        var ls = Dictionary(uniqueKeysWithValues: zip(Self.laneKeys, lanes.map(\.json)))
        for (c, l) in consonant.enumerated() where l.trajectories.contains(where: { !$0.isSilent }) {
            ls[Self.consonantKeys[c]] = l.json(consonant: c)
        }
        o["lanes"] = .object(ls)
        if !events.isEmpty {
            o["events"] = .array(events.map { e in
                var d: [String: JSONValue] = ["t": .number((e.t * 1000).rounded() / 1000), "kind": .string(e.kind.rawValue)]
                if let v = e.dur { d["dur"] = .number((v * 1000).rounded() / 1000) }
                if let v = e.level { d["level"] = .number((v * 1000).rounded() / 1000) }
                return .object(d)
            })
        }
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
        let events = (json.objectValue?["events"]?.arrayValue ?? []).compactMap { j -> VocalEvent? in
            guard let o = j.objectValue, let t = o["t"]?.doubleValue, t.isFinite, t >= 0,
                  let k = o["kind"]?.stringValue.flatMap(VocalEvent.Kind.init(rawValue:)) else { return nil }
            return VocalEvent(t: t, kind: k, dur: o["dur"]?.doubleValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                              level: o["level"]?.doubleValue.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil })
        }
        self.init(lanes: Self.laneKeys.map { FormantLane(json: lanes?[$0]) }, voice: voice,
                  consonant: Self.consonantKeys.indices.map { FormantLane(json: lanes?[Self.consonantKeys[$0]], consonant: $0) },
                  events: events)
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
        ft.consonant = ft.consonant.map { $0.normalized(duration: dur) }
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
        ft.consonant = ft.consonant.map { $0.normalized(duration: dur) }
        ft.events = ft.events.filter { $0.t.isFinite && $0.t >= 0 && $0.t <= max(dur, 0) }.sorted { $0.t < $1.t }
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

/// The voice's own formant as trajectories: each sung stretch cut into simple bends (or Fixed where it
/// holds still) that follow it within `tolerance`, end to start.
public enum FormantFit {
    /// How far a fitted trajectory may stray from the voice's formant (2.5%, under what the ear hears).
    public static let tolerance = 0.025

    /// Trajectories covering [from, to) seconds: fitted where the voice sings (`hz` per 10 ms frame, 0
    /// where it does not), silence elsewhere. A run touching `from` starts on `startHz`, one touching `to`
    /// ends on `endHz`, when given.
    public static func fit(_ hz: [Double], from: Double, to: Double, startHz: Double? = nil, endHz: Double? = nil,
                           breaks: [Double] = [], tolerance: Double = tolerance) -> [FormantTrajectory] {
        fit([hz], from: from, to: to, startHz: [startHz], endHz: [endHz], breaks: breaks, tolerance: tolerance)[0]
    }

    /// Several formants fitted together (one `hz` row each): their trajectories end at the same times,
    /// each as long as every formant stays within tolerance. Sung where every row is above 0.
    public static func fit(_ hz: [[Double]], from: Double, to: Double, startHz: [Double?], endHz: [Double?],
                           breaks: [Double] = [], tolerance: Double = tolerance) -> [[FormantTrajectory]] {
        let L = hz.count
        var out = [[FormantTrajectory]](repeating: [], count: L)
        guard L > 0, to - from > 1e-6 else { return out }
        let rate = VocalPart.frameRate
        let count = hz.map(\.count).min()!
        let k0 = max(0, Int((from * rate).rounded())), k1 = min(count, Int((to * rate).rounded()))
        var at = from
        func silence(until t: Double) {
            if t - at > 1e-6 { for q in 0..<L { out[q].append(.silence(t - at)) } }
            at = max(at, t)
        }
        func sung(_ k: Int) -> Bool { hz.allSatisfy { $0[k] > 0 } }
        var k = k0
        while k < k1 {
            guard sung(k) else { k += 1; continue }
            var e = k
            while e < k1, sung(e) { e += 1 }
            let ts = k == k0 ? from : Double(k) / rate, te = e == k1 ? to : Double(e) / rate
            if te - ts >= FormantLane.minDuration {
                silence(until: ts)
                var times = (k..<e).map { Double($0) / rate }
                var logs = hz.map { row in (k..<e).map { log2(row[$0]) } }
                times[0] = ts
                times.append(te); for q in 0..<L { logs[q].append(logs[q].last!) }
                // the points a trajectory must end on: the breaks inside the run, not too near its ends or each other
                var must = Set<Int>(), last = ts
                for b in breaks where b > ts && b < te {
                    // times[j] is frame k + j (the first and last are the run's own ends)
                    let j = Int((b * rate).rounded()) - k
                    guard j > 0, j < times.count - 1, times[j] - last >= FormantLane.minDuration,
                          te - times[j] >= FormantLane.minDuration else { continue }
                    must.insert(j); last = times[j]
                }
                let r = run(times: times, logs: logs, startLogs: (0..<L).map { k == k0 ? startHz[$0].map(log2) : nil },
                            endLogs: (0..<L).map { e == k1 ? endHz[$0].map(log2) : nil }, must: must, tolerance: log2(1 + tolerance))
                for q in 0..<L { out[q] += r[q] }
                at = te
            }
            k = e
        }
        silence(until: to)
        return out
    }

    /// One trajectory per formant over [from, to) (no fitting inside: another lane's drawn trajectory
    /// spans it), from the voice's first sung value there to its last; silence where it does not sing.
    public static func span(_ hz: [Double], from: Double, to: Double, startHz: Double?, endHz: Double?) -> FormantTrajectory {
        let rate = VocalPart.frameRate
        let k0 = max(0, Int((from * rate).rounded())), k1 = min(hz.count, max(k0 + 1, Int((to * rate).rounded())))
        let sung = (k0..<max(k0, k1)).filter { hz.indices.contains($0) && hz[$0] > 0 }
        guard let f = sung.first, let l = sung.last else { return .silence(to - from) }
        let a = startHz ?? hz[f], b = endHz ?? hz[l]
        return abs(log2(b / a)) < 0.002 && endHz == nil
            ? FormantTrajectory(id: 0, hz: [a], durTot: to - from, fromVoice: true)
            : FormantTrajectory(id: 1, hz: [a, b], durTot: to - from, fromVoice: true)
    }

    /// One sung run: greedy, each bend as long as every formant stays within tolerance (and at least
    /// `minDuration`).
    static func run(times: [Double], logs: [[Double]], startLogs: [Double?], endLogs: [Double?], must: Set<Int> = [], tolerance tol: Double) -> [[FormantTrajectory]] {
        let m = times.count - 1, L = logs.count
        var out = [[FormantTrajectory]](repeating: [], count: L)
        var j0 = 0
        var a = (0..<L).map { startLogs[$0] ?? logs[$0][0] }
        func fits(_ j1: Int) -> Bool {
            let t0 = times[j0], span = times[j1] - t0
            for q in 0..<L {
                let b = logs[q][j1]
                for j in (j0 + 1)..<j1 {
                    let x = (times[j] - t0) / span
                    let v = a[q] + (b - a[q]) * (0.5 - cos(Double.pi * x) / 2)
                    if abs(v - logs[q][j]) > tol { return false }
                }
            }
            return true
        }
        while j0 < m {
            let limit = must.filter { $0 > j0 }.min() ?? m
            var best = j0 + 1
            while best < limit, times[best] - times[j0] < FormantLane.minDuration { best += 1 }
            var j1 = best + 1
            while j1 <= limit, fits(j1) { best = j1; j1 += 1 }
            // never leave a piece too short to keep
            if best < limit, times[limit] - times[best] < FormantLane.minDuration { best = limit }
            let dur = times[best] - times[j0]
            for q in 0..<L {
                var b = best == m ? (endLogs[q] ?? logs[q][m]) : logs[q][best]
                // holding still: Fixed, and the next one starts where it is (unless an end is pinned there)
                let still = abs(b - a[q]) < 0.002 && !(best == m && endLogs[q] != nil && b != a[q])
                if still { b = a[q] }
                out[q].append(still ? FormantTrajectory(id: 0, hz: [exp2(a[q])], durTot: dur, fromVoice: true)
                                    : FormantTrajectory(id: 1, hz: [exp2(a[q]), exp2(b)], durTot: dur, fromVoice: true))
                a[q] = b
            }
            j0 = best
        }
        return out
    }
}
