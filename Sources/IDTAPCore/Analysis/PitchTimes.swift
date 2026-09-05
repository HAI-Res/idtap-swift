// analysis.ts: PitchTimes, condensedDurations, durationsOfPitchOnsets, segmentByDuration,
// patternCounter, argSort, chromaSeqToCondensedPitchNums. Pure functions over trajectories.

import Foundation

/// A pitch as an analysis names it: a number (pitch number, chroma, degree), a spelling, or
/// silence.
public enum PitchValue: Hashable, Sendable, CustomStringConvertible {
    case silence
    case number(Int)
    case string(String)

    public var description: String {
        switch self {
        case .silence: return "silence"
        case .number(let n): return String(n)
        case .string(let s): return s
        }
    }
    public var intValue: Int? { if case .number(let n) = self { return n }; return nil }
}

public struct PitchTime: Equatable, Sendable {
    public var time: Double
    public var pitch: PitchValue
    public var articulation: Bool
}

public struct PitchDuration: Equatable, Sendable {
    public var dur: Double
    public var pitch: PitchValue
}

public struct PitchPattern: Equatable, Sendable {
    public var pattern: [PitchValue]
    public var count: Int
}

public enum Analysis {

    static func value(of pitch: Pitch, _ outputType: PitchOutputType) -> PitchValue {
        switch outputType {
        case .pitchNumber: return .number(pitch.numberedPitch)
        case .chroma: return .number(pitch.chroma)
        case .sargamLetter: return .string(pitch.sargamLetter)
        case .octavedSargamLetter: return .string(pitch.octavedSargamLetter)
        case .scaleDegree: return .number(pitch.scaleDegree)
        case .octavedScaleDegree: return .string(pitch.octavedScaleDegree)
        }
    }

    /// `PitchTimes`: the onset time of every pitch (and silence) across the trajectories laid end
    /// to end, with whether it is articulated (first pitch of a trajectory that has an
    /// articulation at its start); exact-duplicate and same-time entries are dropped.
    public static func pitchTimes(_ trajs: [Trajectory], outputType: PitchOutputType = .pitchNumber) -> [PitchTime] {
        var out: [PitchTime] = []
        var start = 0.0
        for traj in trajs {
            let art = traj.articulations["0"] ?? traj.articulations["0.00"]
            if traj.id == 12 {
                out.append(PitchTime(time: start, pitch: .silence, articulation: false))
                start += traj.durTot
                continue
            }
            let trajStart = start
            for (pIdx, pitch) in traj.pitches.enumerated() {
                out.append(PitchTime(time: start, pitch: value(of: pitch, outputType), articulation: pIdx == 0 && art != nil))
                if pIdx < traj.pitches.count - 1, let da = traj.durArray, da.indices.contains(pIdx) {
                    start += da[pIdx] * traj.durTot
                }
            }
            // DIVERGENCE (deliberate): the reference never advances past the last pitch, which is
            // only right for the two-pitch fixed trajectories the web creates; a one-pitch fixed
            // trajectory would take no time at all. Same result on web data.
            start = trajStart + traj.durTot
        }
        let first = out
        out = first.enumerated().filter { i, o in
            i == first.count - 1 || !(o.pitch == first[i + 1].pitch && o.time == first[i + 1].time)
        }.map(\.element)
        let second = out
        out = second.enumerated().filter { i, o in
            i == 0 || i == second.count - 1 || o.time != second[i + 1].time
        }.map(\.element)
        if outputType == .chroma {
            out = out.map { pt in
                guard let n = pt.pitch.intValue else { return pt }
                return PitchTime(time: pt.time, pitch: .number(Pitch.pitchNumberToChroma(n)), articulation: pt.articulation)
            }
        }
        return out
    }

    /// Onset times collapsed into runs of one pitch, with their durations; silences shorter than
    /// `maxSilence` are absorbed into the preceding pitch, longer ones keep the remainder.
    static func runs(_ trajs: [Trajectory], outputType: PitchOutputType, maxSilence: Double) -> [PitchDuration] {
        var pts = pitchTimes(trajs)
        if outputType == .chroma {
            pts = pts.map { pt in
                guard let n = pt.pitch.intValue else { return pt }
                return PitchTime(time: pt.time, pitch: .number(Pitch.pitchNumberToChroma(n)), articulation: pt.articulation)
            }
        }
        let all = pts
        pts = all.enumerated().filter { i, o in i == 0 || o.pitch != all[i - 1].pitch }.map(\.element)
        let endTime = trajs.reduce(0) { $0 + $1.durTot }
        let ends = Array(pts.map(\.time).dropFirst()) + [endTime]
        let durations = pts.enumerated().map { i, o in PitchDuration(dur: ends[i] - o.time, pitch: o.pitch) }
        var condensed: [PitchDuration] = []
        for (idx, obj) in durations.enumerated() {
            if obj.pitch == .silence {
                if idx == 0 || condensed.isEmpty {
                    condensed.append(obj)
                } else if obj.dur < maxSilence {
                    condensed[condensed.count - 1].dur += obj.dur
                } else {
                    condensed[condensed.count - 1].dur += maxSilence
                    condensed.append(PitchDuration(dur: obj.dur - maxSilence, pitch: obj.pitch))
                }
            } else {
                condensed.append(obj)
            }
        }
        return condensed
    }

    /// `condensedDurations`.
    public static func condensedDurations(_ trajs: [Trajectory], outputType: PitchOutputType = .pitchNumber,
                                          maxSilence: Double = 5, excludeSilence: Bool = true) -> [PitchDuration] {
        let condensed = runs(trajs, outputType: outputType, maxSilence: maxSilence)
        return excludeSilence ? condensed.filter { $0.pitch != .silence } : condensed
    }

    /// `durationsOfPitchOnsets`: total time per pitch across the runs. DIVERGENCE (deliberate):
    /// the reference only returns for `proportional` (its cumulative branch falls through to
    /// undefined); here both count types return.
    public static func durationsOfPitchOnsets(_ trajs: [Trajectory], outputType: PitchOutputType = .pitchNumber,
                                              countType: CountType = .cumulative, excludeSilence: Bool = true,
                                              maxSilence: Double = 5) -> [String: Double] {
        var condensed = runs(trajs, outputType: outputType, maxSilence: maxSilence)
        var totals: [String: Double] = [:]
        for c in condensed { totals[c.pitch.description, default: 0] += c.dur }
        if excludeSilence {
            totals.removeValue(forKey: "silence")
            condensed = condensed.filter { $0.pitch != .silence }
        }
        if countType == .proportional {
            let total = condensed.reduce(0) { $0 + $1.dur }
            if total > 0 { for k in totals.keys { totals[k]! /= total } }
        }
        return totals
    }

    public enum SegmentAnchor: Sendable { case left, right, rounded }

    /// `segmentByDuration`: the track's trajectories binned into `duration`-second windows by
    /// their start, end or centre; a trailing silence is dropped; empty bins removed on request.
    public static func segmentByDuration(_ piece: Piece, duration: Double = 10, type: SegmentAnchor = .rounded,
                                         track: Int = 0, removeEmpty: Bool = true) -> [[Trajectory]] {
        let durTot = piece.durTot ?? 0
        let n = Int(ceil(durTot / duration))
        var segments = [[Trajectory]](repeating: [], count: max(n, 0))
        let trajs = piece.allTrajectories(track: track)
        let starts = getStarts(trajs.map(\.durTot))
        for (i, traj) in trajs.enumerated() {
            let start = starts[i], end = start + traj.durTot
            let idx: Int
            if Int(floor(start / duration)) == Int(floor(end / duration)) {
                idx = Int(floor(start / duration))
            } else {
                switch type {
                case .left: idx = Int(floor(start / duration))
                case .right: idx = Int(floor(end / duration))
                case .rounded: idx = Int(floor((start + end) / 2 / duration))
                }
            }
            if !(i == trajs.count - 1 && traj.id == 12), segments.indices.contains(idx) { segments[idx].append(traj) }
        }
        return removeEmpty ? segments.filter { !$0.isEmpty } : segments
    }

    /// `patternCounter`: counts every run of `size` consecutive pitches (silences longer than
    /// `maxLagTime` break a run; a repeated pitch only counts again when re-articulated).
    public static func patternCounter(_ trajs: [Trajectory], size: Int = 2, maxLagTime: Double = 3, sort: Bool = true,
                                      outputType: PitchOutputType = .pitchNumber, targetPitch: PitchValue? = nil,
                                      minSize: Int = 1) -> [PitchPattern] {
        var pts = pitchTimes(trajs, outputType: outputType)
        // The reference splices while iterating, so an element right after a removal is skipped.
        var idx = 0
        while idx < pts.count {
            if idx > 0, pts[idx].pitch == pts[idx - 1].pitch, !pts[idx].articulation {
                pts.remove(at: idx)
                idx += 1   // the JS forEach index advances past the element that slid into place
            } else {
                idx += 1
            }
        }
        let endTime = trajs.reduce(0) { $0 + $1.durTot }
        let ends = Array(pts.map(\.time).dropFirst()) + [endTime]
        let durations = pts.enumerated().map { i, o in PitchDuration(dur: ends[i] - o.time, pitch: o.pitch) }
        var condensed: [PitchDuration] = []
        for (i, obj) in durations.enumerated() {
            if obj.pitch == .silence {
                if i == 0 || condensed.isEmpty {
                    condensed.append(obj)
                } else if obj.dur < maxLagTime {
                    condensed[condensed.count - 1].dur += obj.dur
                } else {
                    condensed[condensed.count - 1].dur += maxLagTime
                    condensed.append(PitchDuration(dur: obj.dur - maxLagTime, pitch: obj.pitch))
                }
            } else {
                condensed.append(obj)
            }
        }
        var counts: [[PitchValue]: Int] = [:]
        var order: [[PitchValue]] = []
        var sub: [PitchValue] = []
        for obj in condensed {
            if obj.pitch == .silence {
                sub = []
            } else if sub.count < size {
                sub.append(obj.pitch)
            } else {
                sub.removeFirst()
                sub.append(obj.pitch)
                if counts[sub] == nil { order.append(sub) }
                counts[sub, default: 0] += 1
            }
        }
        var out = order.map { PitchPattern(pattern: $0, count: counts[$0]!) }
        if sort { out.sort { $0.count > $1.count } }
        if let targetPitch { out = out.filter { $0.pattern.last == targetPitch } }
        return out.filter { $0.count >= minSize }
    }

    public static func argSort(_ arr: [Double]) -> [Int] { arr.indices.sorted { arr[$0] < arr[$1] } }

    /// `chromaSeqToCondensedPitchNums`: folds chromas into the tightest octave span by putting
    /// the pitches after the largest gap an octave down.
    public static func chromaSeqToCondensedPitchNums(_ chromaSeq: [Int]) -> [Int] {
        guard !chromaSeq.isEmpty else { return [] }
        let sortIdxs = argSort(chromaSeq.map(Double.init))
        let dblArgSort = argSort(sortIdxs.map(Double.init))
        let sorted = sortIdxs.map { chromaSeq[$0] }
        let difs = sorted.enumerated().map { i, p in i == sorted.count - 1 ? sorted[0] - (p - 12) : sorted[i + 1] - p }
        let maxDifIdx = difs.indices.max { difs[$0] < difs[$1] }!
        let folded = sorted.enumerated().map { i, p in i > maxDifIdx ? p - 12 : p }
        return dblArgSort.map { folded[$0] }
    }
}
