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
    /// Also its consonant lanes and events (`applyConsonants`, `applyEvents`).
    @discardableResult
    public static func apply(_ part: VocalPart, rows: inout [Double], frames: Int, tractScale: Double = 1) -> Bool {
        guard rows.count == rowCount * frames, frames > 0 else { return false }
        let a = applyFormants(part, rows: &rows, frames: frames, tractScale: tractScale)
        let b = applyConsonants(part, rows: &rows, frames: frames)
        let c = applyEvents(part, rows: &rows, frames: frames)
        return a || b || c
    }

    private static func applyFormants(_ part: VocalPart, rows: inout [Double], frames: Int, tractScale: Double) -> Bool {
        guard let lanes = part.formants, lanes.count == 3 else { return false }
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

    // MARK: Consonant lanes and events

    public static let gainRow = 1
    public static let voicingRow = 14
    public static let nasalRow = 15
    public static let noiseModRow = 26
    public static let noiseRow = 27
    public static let noiseBands = 40
    /// A noise band's gain at its peak for a noise level of 1: about the voice's own /ʃ/.
    public static let noisePeakGain = 1.0
    /// The nasal pole, Hz and bandwidth; the zero moves from it (no nasality) toward the nasal's own.
    public static let nasalPole = (hz: 270.0, bw: 90.0)

    /// A 0–1 level in dB, as the reference synth: −40 dB × (1 − v), off only at 0.
    public static func db(_ v: Double) -> Double { v > 0 ? -40 * (1 - min(v, 1)) : -99 }
    /// The voice's noise bands' centres, Hz (idtap-klatt `noise_bank.rs`: 200 Hz–16 kHz, log spaced).
    public static let bandCentres: [Double] = (0..<40).map { 200 * pow(80, Double($0) / 39) }
    /// A band-pass's Q from the noise spread (0 narrow … 1 broad), as the reference synth.
    public static func q(spread: Double) -> Double { 0.6 + pow(1 - min(max(spread, 0), 1), 2) * 5.4 }
    static func bandPass(_ f: Double, _ fc: Double, _ q: Double) -> Double { 1 / sqrt(1 + q * q * pow(f / fc - fc / f, 2)) }
    /// The 40 band gains of noise at level `level` (0–1) through a band-pass at `fc` of quality `q`. The
    /// level is −`dbRange` × (1 − level) dB: 40 for the AF lane, 20 (gentler) for bursts and delays.
    public static func noiseBands(level: Double, fc: Double, q: Double, dbRange: Double = 40) -> [Double] {
        guard level > 0 else { return [Double](repeating: 0, count: noiseBands) }
        let peak = noisePeakGain * pow(10, -dbRange * (1 - min(level, 1)) / 20) * sqrt(q / self.q(spread: 0.5))
        return bandCentres.map { peak * bandPass($0, fc, q) }
    }

    /// The nasal zero's target for each nasal consonant: where NC = 1 takes it.
    static func nasalTarget(_ ipa: String?) -> Double? {
        guard let c = ipa?.trimmingCharacters(in: .whitespaces), let f = c.first else { return nil }
        switch f { case "m", "ɱ": return 1000; case "n", "ɲ", "ɳ": return 1800; case "ŋ": return 3000; default: return nil }
    }

    /// Noise where the track is silent would be muted by the loudness row: there it takes the nearest
    /// sung frame's loudness (or 1).
    static func ensureGain(_ rows: inout [Double], _ frames: Int, _ k: Int) {
        let g = gainRow * frames
        guard rows[g + k] <= 0 else { return }
        for d in 1...30 {
            if k - d >= 0, rows[g + k - d] > 0 { rows[g + k] = rows[g + k - d]; return }
            if k + d < frames, rows[g + k + d] > 0 { rows[g + k] = rows[g + k + d]; return }
        }
        rows[g + k] = 1
    }

    /// Applies a part's consonant lanes (`VocalPart.consonants`) where they are drawn:
    /// - AV → the cascade voicing level (row 14), `db(AV)`;
    /// - NC → the nasal pole and zero (rows 15–18): the zero leaves the pole (no nasality) for the nearest
    ///   nasal consonant's own (m 1 kHz, n 1.8 kHz, ŋ 3 kHz; 1.8 kHz without one), in log, by NC;
    /// - AF, FC, SP → the 40 noise bands (rows 27–66) as a band-pass at FC (default 5 kHz, spread 0.5),
    ///   pulsed by the voicing (row 26) where the frame is voiced, as a voiced fricative is.
    /// FC is in Hz as drawn: the voice's tract scale does not move it.
    static func applyConsonants(_ part: VocalPart, rows: inout [Double], frames: Int) -> Bool {
        guard let c = part.consonants, c.count >= 3 else { return false }
        func val(_ r: Int, _ k: Int) -> Double? {
            guard c.indices.contains(r), c[r].indices.contains(k), c[r][k].isFinite, c[r][k] >= 0 else { return nil }
            return c[r][k]
        }
        // where the nasal consonants are
        let nasals: [(Double, Double)] = part.spans.flatMap { s -> [(Double, Double)] in
            var out: [(Double, Double)] = []
            if let t = nasalTarget(s.onset) { out.append((s.start, t)) }
            if let t = nasalTarget(s.coda) { out.append((s.end, t)) }
            return out
        }
        var changed = false
        for k in 0..<frames {
            if let av = val(0, k) { rows[voicingRow * frames + k] = db(av); changed = true }
            if let nc = val(1, k) {
                let t = Double(k) / VocalPart.frameRate
                let target = nasals.filter { abs($0.0 - t) < 0.3 }.min { abs($0.0 - t) < abs($1.0 - t) }?.1 ?? 1800
                let zero = exp(log(nasalPole.hz) + min(max(nc, 0), 1) * (log(target) - log(nasalPole.hz)))
                rows[nasalRow * frames + k] = nasalPole.hz
                rows[(nasalRow + 1) * frames + k] = nasalPole.bw
                rows[(nasalRow + 2) * frames + k] = zero
                rows[(nasalRow + 3) * frames + k] = nasalPole.bw
                changed = true
            }
            if let af = val(2, k) {
                let g = noiseBands(level: af, fc: val(3, k) ?? 5000, q: q(spread: val(4, k) ?? 0.5))
                for b in 0..<noiseBands { rows[(noiseRow + b) * frames + k] = g[b] }
                let v = rows[voicingRow * frames + k]
                rows[noiseModRow * frames + k] = af > 0 && v > -40 ? min(max((v + 40) / 40, 0), 1) : 0
                if af > 0 { ensureGain(&rows, frames, k) }
                changed = true
            }
        }
        return changed
    }

    /// An event's level is −20 dB × (1 − level): a soft release (0.35) is −13 dB, not gone.
    public static let eventDbRange = 20.0

    /// Applies a part's events (`VocalPart.events`), after the lanes:
    /// - closure: voicing and noise off over its length;
    /// - burst: one frame of broad noise at its level, centred on FC where drawn (else 4 kHz), voicing off;
    /// - vot: voicing off over its length, with aspiration (noise shaped by the frame's F1–F3) at its level.
    static func applyEvents(_ part: VocalPart, rows: inout [Double], frames: Int) -> Bool {
        guard let events = part.events, !events.isEmpty else { return false }
        var changed = false
        for e in events where e.t.isFinite {
            let k0 = Int((e.t * VocalPart.frameRate).rounded())
            let k1 = e.kind == .burst ? k0 + 1 : max(k0 + 1, Int(((e.t + e.length) * VocalPart.frameRate).rounded()))
            for k in max(k0, 0)..<min(k1, frames) {
                rows[voicingRow * frames + k] = -99
                rows[noiseModRow * frames + k] = 0
                let g: [Double]
                switch e.kind {
                case .closure:
                    g = [Double](repeating: 0, count: noiseBands)
                case .burst:
                    let fc = part.consonants.flatMap { $0.indices.contains(3) && $0[3].indices.contains(k) && $0[3][k] > 0 ? $0[3][k] : nil } ?? 4000
                    g = noiseBands(level: e.strength, fc: fc, q: q(spread: 0.9), dbRange: eventDbRange)
                    ensureGain(&rows, frames, k)
                case .vot:
                    let f = (0..<3).map { rows[(firstFormantRow + $0) * frames + k] }
                    let parts = f.filter { $0 > 0 }.map { noiseBands(level: e.strength, fc: $0, q: 4, dbRange: eventDbRange) }
                    g = (0..<noiseBands).map { b in parts.map { $0[b] }.max() ?? 0 }
                    ensureGain(&rows, frames, k)
                }
                for b in 0..<noiseBands { rows[(noiseRow + b) * frames + k] = g[b] }
                changed = true
            }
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
    public var hasFormantEdits: Bool {
        (formants?.contains { $0.contains { $0 > 0 } } ?? false) || (consonants?.contains { $0.contains { $0 >= 0 } } ?? false)
            || !(events ?? []).isEmpty
    }

    /// The part without its drawn formants: what the voice's front end is given (they go on its rows).
    public func withoutFormantEdits() -> VocalPart {
        guard formants != nil || consonants != nil || events != nil else { return self }
        var p = self
        p.formants = nil; p.consonants = nil; p.events = nil
        return p
    }

    /// The part with its drawn formants but without its consonant lanes and events.
    public func withConsonantEditsRemoved() -> VocalPart {
        var p = self
        p.consonants = nil; p.events = nil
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
        p.consonants = consonants?.map { lane in (k0...k1).map { lane.indices.contains($0) ? lane[$0] : -1 } }
        p.events = events?.compactMap { e -> VocalEvent? in
            guard e.t + e.length > t0, e.t < t1 else { return nil }
            var e = e
            e.t -= t0
            return e
        }
        return p
    }
}
