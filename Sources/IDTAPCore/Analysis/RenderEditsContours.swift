import Foundation

/// The contour file Render Edits hands to `Tools/model/render_edits.py` (format
/// "render_edits_contours/1"): the pitch the model wrote and the pitch after editing, per 5 ms frame,
/// plus each trajectory's span and pitches. The renderer needs nothing else from the pieces, so it
/// runs without the idtap Python package.
///
/// It matches the renderer's own reference export (`track_contour` in render_edits.py):
/// - trajectory times are absolute: phrase start + trajectory start, as the piece computes them on
///   load (the phrase's durArray × durTot overrides each trajectory's stored durTot);
/// - frames i0 = round(start/hop) ..< i1 = round(end/hop) take the trajectory's pitch at
///   x = (k − i0 + 0.5) / (i1 − i0); later trajectories overwrite earlier ones;
/// - cents are against the raga's fundamental; silence (id 12) leaves nil and has no pitches;
/// - values are rounded as the reference rounds them (cents 3 places, times 6, Hz 4).
public enum RenderEditsContours {
    public static let format = "render_edits_contours/1"
    public static let hop = 0.005

    public struct Span: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var id: Int
        public var pitchesHz: [Double]
    }

    public struct Track: Equatable, Sendable {
        public var cents: [Double?]
        public var trajectories: [Span]
    }

    /// One track's contour. `tonic` defaults to the piece's raga fundamental.
    public static func track(_ piece: Piece, track index: Int, tonic: Double? = nil) -> Track {
        guard piece.phraseGrid.indices.contains(index) else { return Track(cents: [], trajectories: []) }
        let sa = tonic ?? piece.raga.fundamental
        var spans: [(Double, Double, Trajectory)] = []
        for phrase in piece.phraseGrid[index] {
            let p0 = phrase.startTime ?? 0
            for tr in phrase.trajectories {
                let t0 = p0 + (tr.startTime ?? 0)
                spans.append((t0, t0 + tr.durTot, tr))
            }
        }
        let n = spans.last.map { Int(($0.1 / hop).rounded(.toNearestOrEven)) } ?? 0
        var cents = [Double?](repeating: nil, count: max(n, 0))
        for (t0, t1, tr) in spans where tr.id != 12 {
            let i0 = Int((t0 / hop).rounded(.toNearestOrEven))
            let i1 = min(n, Int((t1 / hop).rounded(.toNearestOrEven)))
            guard i1 > i0, i0 >= 0 else { continue }
            for k in i0..<i1 {
                let x = (Double(k - i0) + 0.5) / Double(i1 - i0)
                let f = tr.compute(x)
                guard f > 0, f.isFinite else { cents[k] = nil; continue }
                cents[k] = round(1200 * log2(f / sa), places: 3)
            }
        }
        let list = spans.map { t0, t1, tr in
            Span(start: round(t0, places: 6), end: round(t1, places: 6), id: tr.id,
                 pitchesHz: tr.id == 12 ? [] : tr.pitches.map { round($0.frequency, places: 4) })
        }
        return Track(cents: cents, trajectories: list)
    }

    /// The whole file: `orig` (the model's output, track `origTrack`) against `edited` (the piece as
    /// saved, track `editedTrack`), both in cents against the model output's Sa.
    public static func file(orig: Piece, origTrack: Int = 0, edited: Piece, editedTrack: Int = 0) -> [String: Any] {
        let sa = orig.raga.fundamental
        func obj(_ t: Track) -> [String: Any] {
            ["cents": t.cents.map { $0.map { $0 as Any } ?? NSNull() },
             "trajectories": t.trajectories.map { ["start_s": $0.start, "end_s": $0.end, "id": $0.id, "pitches_hz": $0.pitchesHz] as [String: Any] }]
        }
        return ["format": format, "hop_s": hop, "tonic_hz": sa,
                "orig": obj(track(orig, track: origTrack, tonic: sa)),
                "edited": obj(track(edited, track: editedTrack, tonic: sa))]
    }

    public static func data(orig: Piece, origTrack: Int = 0, edited: Piece, editedTrack: Int = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: file(orig: orig, origTrack: origTrack, edited: edited, editedTrack: editedTrack))
    }

    /// Python's round(): half to even, at `places` decimals.
    static func round(_ v: Double, places: Int) -> Double {
        let m = pow(10, Double(places))
        return (v * m).rounded(.toNearestOrEven) / m
    }
}

/// Compares one side ("orig" or "edited") of two contour files as parsed JSON: the same frames
/// silent, voiced frames within `centsTolerance`, and the same trajectory list (ids, times within
/// 1 µs, pitches within 0.0001 Hz). Used to check the app's export against the Python reference.
public enum RenderEditsContoursCompare {
    public struct Report: Sendable {
        public var ok: Bool
        public var maxCentsDiff: Double
        public var summary: String
    }

    public static func compare(_ a: [String: Any], _ b: [String: Any], centsTolerance: Double = 0.01) -> Report {
        let ca = (a["cents"] as? [Any]) ?? [], cb = (b["cents"] as? [Any]) ?? []
        func num(_ v: Any) -> Double? { (v as? NSNumber)?.doubleValue }
        var problems: [String] = []
        var maxDiff = 0.0, silenceMismatch = 0, firstBad: Int?
        if ca.count != cb.count { problems.append("\(ca.count) vs \(cb.count) frames") }
        for k in 0..<min(ca.count, cb.count) {
            switch (num(ca[k]), num(cb[k])) {
            case let (x?, y?):
                let d = abs(x - y)
                maxDiff = max(maxDiff, d)
                if d > centsTolerance, firstBad == nil { firstBad = k }
            case (nil, nil): break
            default:
                silenceMismatch += 1
                if firstBad == nil { firstBad = k }
            }
        }
        if maxDiff > centsTolerance { problems.append(String(format: "max cents diff %.4f", maxDiff)) }
        if silenceMismatch > 0 { problems.append("\(silenceMismatch) frames silent on one side only") }
        if let firstBad { problems.append("first difference at frame \(firstBad)") }
        let ta = (a["trajectories"] as? [[String: Any]]) ?? [], tb = (b["trajectories"] as? [[String: Any]]) ?? []
        if ta.count != tb.count { problems.append("\(ta.count) vs \(tb.count) trajectories") }
        var trajBad = 0
        for (x, y) in zip(ta, tb) {
            let same = (x["id"] as? Int) == (y["id"] as? Int)
                && abs((num(x["start_s"] as Any) ?? .nan) - (num(y["start_s"] as Any) ?? .nan)) <= 1e-6
                && abs((num(x["end_s"] as Any) ?? .nan) - (num(y["end_s"] as Any) ?? .nan)) <= 1e-6
                && {
                    let px = (x["pitches_hz"] as? [Any])?.compactMap(num) ?? [], py = (y["pitches_hz"] as? [Any])?.compactMap(num) ?? []
                    return px.count == py.count && zip(px, py).allSatisfy { abs($0 - $1) <= 1e-4 }
                }()
            if !same { trajBad += 1 }
        }
        if trajBad > 0 { problems.append("\(trajBad) trajectories differ") }
        return Report(ok: problems.isEmpty, maxCentsDiff: maxDiff,
                      summary: problems.isEmpty ? String(format: "%d frames, %d trajectories, max %.4f c", ca.count, ta.count, maxDiff)
                                                : problems.joined(separator: "; "))
    }
}
