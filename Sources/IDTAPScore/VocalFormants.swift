// VocalFormants — formants drawn by hand (the Formants panel) as the Klatt voice takes them.
//
// The voice's front end turns a vocal track into 70 control rows every 10 ms (VocalPart, idtap-klatt
// `src/render.rs`); rows 2, 3 and 4 are F1, F2 and F3 in Hz. A vocal track may carry three lanes of formant
// trajectories, drawn independently of its notes (IDTAPCore `FormantTrack`). Where a lane has a value, it
// replaces that formant; where it is silent, the voice sings its own. The lanes are drawn for the voice
// before its tract scale (a constant of the singer's voice), which multiplies them as it does every formant.
//
// At the edges of a drawn stretch the voice's own value and the drawn one are crossfaded (in log frequency)
// over about 50 ms, and every frame is kept in order (F1 < F2 < F3 < F4, with room between them), as the
// voice's own tables are.

import Foundation

/// The constants of a singer's voice that a transcription may set for itself (the Formants panel): the same
/// four numbers as a voice preset (IDTAPAudio `VocalVoice`).
public struct FileVoice: Sendable, Equatable, Codable {
    public var openPhase: Double
    public var tiltDb: Double
    public var tractScale: Double
    public var bandwidthScale: Double

    public init(openPhase: Double = 0.7, tiltDb: Double = 0, tractScale: Double = 1, bandwidthScale: Double = 1) {
        self.openPhase = openPhase; self.tiltDb = tiltDb; self.tractScale = tractScale; self.bandwidthScale = bandwidthScale
    }

    /// The ranges the panel offers; a value outside one (a damaged file) is cut to it.
    public static let openPhaseRange = 0.3...0.95
    public static let tiltRange = 0.0...24.0
    public static let tractScaleRange = 0.7...1.4
    public static let bandwidthScaleRange = 0.4...3.0

    public var clamped: FileVoice {
        func c(_ v: Double, _ r: ClosedRange<Double>, _ d: Double) -> Double { v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : d }
        return FileVoice(openPhase: c(openPhase, Self.openPhaseRange, 0.7), tiltDb: c(tiltDb, Self.tiltRange, 0),
                         tractScale: c(tractScale, Self.tractScaleRange, 1), bandwidthScale: c(bandwidthScale, Self.bandwidthScaleRange, 1))
    }
}

public enum VocalFormants {
    /// The voice's control rows (idtap-klatt `render.rs`).
    public static let rowCount = 70
    /// F1 is this row; F2…F6 follow it.
    public static let firstFormantRow = 2
    /// Frames each side of the crossfade window at a drawn stretch's edges.
    static let fadeFrames = 2
    /// Each formant stays at least this factor above the one below it.
    public static let minSpacing = 1.12
    /// Formants stay in this range, Hz.
    public static let hzRange = 90.0...5_000.0

    /// Applies a part's drawn formants (`VocalPart.formants`) to rows the voice made for it ((70, frames)
    /// row-major), each multiplied by `tractScale`. Returns whether anything changed.
    @discardableResult
    public static func apply(_ part: VocalPart, rows: inout [Double], frames: Int, tractScale: Double = 1) -> Bool {
        guard rows.count == rowCount * frames, frames > 0, let lanes = part.formants, lanes.count == 3 else { return false }
        let scale = tractScale.isFinite && tractScale > 0 ? tractScale : 1
        let base = firstFormantRow * frames
        var targets = [[Double]](repeating: [], count: 3), weights = [[Double]](repeating: [], count: 3)
        var any = false
        for q in 0..<3 {
            let lane = (0..<frames).map { k in lanes[q].indices.contains(k) && lanes[q][k].isFinite && lanes[q][k] > 0 ? lanes[q][k] * scale : 0 }
            guard lane.contains(where: { $0 > 0 }) else { weights[q] = []; continue }
            any = true
            // weight: 1 where drawn (it sings exactly what is drawn), easing out over the 2 frames past
            // each edge, with the target held there
            weights[q] = (0..<frames).map { k in
                if lane[k] > 0 { return 1 }
                for d in 1...fadeFrames where (k - d >= 0 && lane[k - d] > 0) || (k + d < frames && lane[k + d] > 0) {
                    return 1 - Double(d) / Double(fadeFrames + 1)
                }
                return 0
            }
            var t = lane
            for k in 0..<frames where t[k] == 0 && weights[q][k] > 0 {
                var d = 1
                while d <= fadeFrames {
                    if k - d >= 0, lane[k - d] > 0 { t[k] = lane[k - d]; break }
                    if k + d < frames, lane[k + d] > 0 { t[k] = lane[k + d]; break }
                    d += 1
                }
            }
            targets[q] = t
        }
        guard any else { return false }
        var changed = false
        for k in 0..<frames {
            guard (0..<3).contains(where: { !weights[$0].isEmpty && weights[$0][k] > 0 }) else { continue }
            var f = (0..<4).map { rows[base + $0 * frames + k] }
            guard f[0] > 0, f[1] > 0, f[2] > 0 else { continue }       // a frame the voice leaves empty
            for q in 0..<3 where !weights[q].isEmpty && weights[q][k] > 0 && targets[q][k] > 0 {
                let w = weights[q][k]
                f[q] = exp(log(f[q]) * (1 - w) + log(targets[q][k]) * w)
            }
            f = ordered(f)
            for q in 0..<4 { rows[base + q * frames + k] = f[q] }
            changed = true
        }
        return changed
    }

    /// F1…F4 in range and in order, each at least `minSpacing` above the one below. F1 gives way downward,
    /// F2, F3 and F4 upward.
    public static func ordered(_ f: [Double]) -> [Double] {
        var f = f.map { min(max($0, hzRange.lowerBound), hzRange.upperBound) }
        if f[1] < f[0] * minSpacing { f[0] = max(hzRange.lowerBound, f[1] / minSpacing) }
        if f[1] < f[0] * minSpacing { f[1] = f[0] * minSpacing }
        if f[2] < f[1] * minSpacing { f[2] = f[1] * minSpacing }
        if f.count > 3, f[3] < f[2] * 1.08 { f[3] = f[2] * 1.08 }
        return f
    }

    /// F1, F2 and F3 of every frame from (70, frames) rows.
    public static func formants(rows: [Double], frames: Int) -> [[Double]] {
        guard rows.count == rowCount * frames else { return [[], [], []] }
        return (0..<3).map { q in
            let r = (firstFormantRow + q) * frames
            return Array(rows[r..<(r + frames)])
        }
    }
}

extension VocalPart {
    /// Whether the part has any drawn formant.
    public var hasFormantEdits: Bool { formants?.contains { $0.contains { $0 > 0 } } ?? false }

    /// The part without its drawn formants: what the voice's front end is given (they go on its rows).
    public func withoutFormantEdits() -> VocalPart {
        guard formants != nil else { return self }
        var p = self
        p.formants = nil
        return p
    }

    /// Where `clip(from:to:)` starts, in this part's seconds: the frame at or before `from`.
    public func clipOrigin(from: Double) -> Double {
        let top = Double(max(f0.count - 1, 0))
        return min(max((from * Self.frameRate + 1e-6).rounded(.down), 0), top) / Self.frameRate
    }

    /// The stretch [from, to] seconds of the part as a part of its own, starting at 0: frames, drawn
    /// formants, and spans that overlap it, moved back by `from`. For hearing or measuring a few seconds.
    public func clip(from: Double, to: Double) -> VocalPart {
        let n = f0.count
        let empty = VocalPart(f0: [0, 0], gain: [0, 0], spans: [], female: female, seed: seed)
        guard from.isFinite, to.isFinite, n >= 2 else { return empty }
        let top = Double(n - 1)
        // (a time on a frame is that frame: 2.2 s is frame 220, not 221)
        let k0 = Int(min(max((from * Self.frameRate + 1e-6).rounded(.down), 0), top))
        let k1 = min(max(Int(min(max((to * Self.frameRate - 1e-6).rounded(.up), 0), top)), k0 + 1), n - 1)
        guard k1 > k0 else { return empty }
        let t0 = Double(k0) / Self.frameRate, t1 = Double(k1) / Self.frameRate
        let spans = self.spans.compactMap { s -> VocalSpan? in
            guard s.end > t0, s.start < t1 else { return nil }
            var s = s
            s.start -= t0; s.end -= t0
            s.syllable?.start -= t0
            return s
        }
        var p = VocalPart(f0: Array(f0[k0...k1]), gain: Array(gain[k0...k1]), spans: spans, female: female, seed: seed)
        p.formants = formants?.map { lane in (k0...k1).map { lane.indices.contains($0) ? lane[$0] : 0 } }
        return p
    }
}
