// VocalPart — a vocal track as IDTAP's Klatt voice takes it.
//
// The voice (HAI-Res/idtap-klatt, shared with the web app and the Python client) does not play
// segments: its front end takes the whole track (f0 and loudness every 10 ms, and one span per sounding
// trajectory with its vowel, consonants and syllable-tier keys) and turns it into the voice's control
// rows. This is that track. Its JSON form (`Codable`) is the crate's `sing::Track`.
//
// Core builds it from the Piece (`VocalTrackBuilder`); a Score made without a Piece (a ScoreDocument
// fixture) gets one from its segments (`VocalPart(segments:)`).

import Foundation

public struct VocalPart: Sendable, Equatable, Codable {
    /// Frames per second of `f0` and `gain`: frame k is at k / 100 s of musical time.
    public static let frameRate = 100.0

    /// Hz per frame; 0 where nothing is sung.
    public var f0: [Double]
    /// Loudness per frame, linear (the trajectory's gain automation); 0 where nothing is sung.
    public var gain: [Double]
    public var spans: [VocalSpan]
    /// A female voice: the vowel table's formants scaled up, unless the track has a voice preset.
    public var female: Bool
    /// Seeds the voice's noise and flutter: the track index.
    public var seed: Int
    /// Formants drawn by hand (VocalFormants): F1, F2 and F3 in Hz per frame, before the voice's tract
    /// scale; 0 where nothing is drawn. Not part of the voice's JSON: applied to the rows it makes.
    public var formants: [[Double]]?
    /// Consonant lanes drawn by hand (VocalFormants): AV, NC, AF (0–1), FC (Hz) and SP (0–1) per frame;
    /// below 0 where nothing is drawn. Not part of the voice's JSON: applied to the rows it makes.
    public var consonants: [[Double]]?
    /// Bursts, closures and voice-onset delays placed by hand (VocalFormants), in this part's seconds.
    public var events: [VocalEvent]?

    enum CodingKeys: String, CodingKey { case f0, gain, spans, female, seed }

    public init(f0: [Double], gain: [Double], spans: [VocalSpan], female: Bool = false, seed: Int = 0) {
        self.f0 = f0; self.gain = gain; self.spans = spans; self.female = female; self.seed = seed
    }

    /// The vowel labels behind `ScoreSegment.vowel`, by index: the transcription's own letters, then
    /// IPA monophthongs (`ipa:<symbol>`), which the voice's front end reads directly.
    public static let vowelNames = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]
    public static let ipaVowelNames = ["ipa:i", "ipa:ɪ", "ipa:e", "ipa:ɛ", "ipa:æ", "ipa:a", "ipa:ɐ", "ipa:ɑ", "ipa:ɔ",
                                       "ipa:o", "ipa:ʊ", "ipa:u", "ipa:y", "ipa:œ", "ipa:ɵ", "ipa:ə"]
    public static let allVowelNames = vowelNames + ipaVowelNames

    /// The longest track there is, in seconds: a day. A duration beyond it (a damaged file) is cut here
    /// rather than asked of the allocator.
    public static let maxDuration = 86_400.0

    /// Number of frames for a track of `duration` seconds (the Python client's rule). A duration that is
    /// not a number, or negative, is an empty track.
    public static func frameCount(duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 2 }
        return max(Int((min(duration, maxDuration) * frameRate).rounded(.up)) + 1, 2)
    }

    /// The frames a sounding stretch [start, end] covers; nil when there are none, or when either time is
    /// not a number.
    public static func frames(start: Double, end: Double, count: Int) -> ClosedRange<Int>? {
        guard !start.isNaN, !end.isNaN, count > 0 else { return nil }
        let hop = 1 / frameRate, top = Double(count)
        // clamped before the conversion: Int() traps on a value it cannot hold
        let k0 = Int(min(max((start / hop - 1e-9).rounded(.up), 0), top))
        let k1 = Int(min(max((end / hop + 1e-9).rounded(.down), -1), top - 1))
        return k0 <= k1 ? k0...k1 : nil
    }

    /// `x`, or 0 when it is not a finite number. A frame of f0 or gain that is NaN or infinite (a damaged
    /// control point) is a frame where nothing is sung; the voice's JSON has no way to write one.
    public static func finite(_ x: Double) -> Double { x.isFinite ? x : 0 }

    /// The part with nothing in it the voice cannot take: f0 and gain 0 where they are not finite, spans
    /// with a time that is not finite left out (and a syllable with one dropped from its span), a
    /// negative seed 0.
    public func sanitized() -> VocalPart {
        var p = self
        if !p.f0.allSatisfy(\.isFinite) { p.f0 = p.f0.map(Self.finite) }
        if !p.gain.allSatisfy(\.isFinite) { p.gain = p.gain.map(Self.finite) }
        if !p.spans.allSatisfy({ $0.start.isFinite && $0.end.isFinite && ($0.syllable.map { $0.start.isFinite && $0.duration.isFinite } ?? true) }) {
            p.spans = p.spans.compactMap { span in
                guard span.start.isFinite, span.end.isFinite else { return nil }
                var span = span
                if let s = span.syllable, !(s.start.isFinite && s.duration.isFinite) { span.syllable = nil }
                return span
            }
        }
        p.seed = max(p.seed, 0)
        return p
    }

    /// A track from a string's segments alone: pitch and gain from their control points, the vowel
    /// from `ScoreSegment.vowel`, no consonants. For scores that were not built from a Piece.
    public init(segments: [ScoreSegment], duration: Double, female: Bool, seed: Int) {
        // a segment whose start or duration is not finite (a damaged score) is not sung
        let sung = segments.filter { $0.start.isFinite && $0.duration.isFinite }
        let end = max(duration.isFinite ? duration : 0, sung.map(\.end).max() ?? 0)
        let n = Self.frameCount(duration: end)
        var f0 = [Double](repeating: 0, count: n), gain = [Double](repeating: 0, count: n)
        var spans: [VocalSpan] = []
        for seg in sung where !seg.silent && seg.duration > 0 && seg.logFreq.count >= 2 {
            var span = VocalSpan(start: seg.start, end: seg.end)
            if let v = seg.vowel, Self.allVowelNames.indices.contains(Int(v)) { span.vowel = Self.allVowelNames[Int(v)] }
            spans.append(span)
            guard let range = Self.frames(start: seg.start, end: seg.end, count: n) else { continue }
            for k in range {
                let x = min(max((Double(k) * (1 / Self.frameRate) - seg.start) / seg.duration, 0), 1)
                func at(_ p: [Float]) -> Double {
                    let y = x * Double(p.count - 1), i = min(Int(y), p.count - 2), f = y - Double(i)
                    return Double(p[i]) * (1 - f) + Double(p[i + 1]) * f
                }
                f0[k] = Self.finite(exp2(at(seg.logFreq)))
                gain[k] = Self.finite((seg.gain?.count ?? 0) >= 2 ? at(seg.gain!) : 1)
            }
        }
        self.init(f0: f0, gain: gain, spans: spans, female: female, seed: max(seed, 0))
    }
}

/// One sounding trajectory.
public struct VocalSpan: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double
    /// A transcription vowel letter or IPA; nil sings `a`.
    public var vowel: String?
    /// IPA of the consonant sung into the start of the span, and out of its end.
    public var onset: String?
    public var coda: String?
    /// The syllable of the tier this trajectory is sung in.
    public var syllable: VocalSyllable?

    public init(start: Double, end: Double, vowel: String? = nil, onset: String? = nil, coda: String? = nil,
                syllable: VocalSyllable? = nil) {
        self.start = start; self.end = end; self.vowel = vowel; self.onset = onset; self.coda = coda
        self.syllable = syllable
    }
}

/// A syllable's pack keys and timing (PROP-8/9). The voice's front end reads the vowel and consonants
/// from the pack, and a measured recipe where the pack has one.
public struct VocalSyllable: Sendable, Equatable, Codable {
    public var start: Double
    /// Seconds the syllable is sung for (to its first silence).
    public var duration: Double
    public var pack: String
    /// Pack keys; more than one is a cluster.
    public var onset: [String]?
    public var nucleus: String?
    public var coda: [String]?
    public var lyricVowel: String?
    /// This span is the syllable's first (it sings the onset) / last (it sings the coda).
    public var first: Bool
    public var last: Bool

    public init(start: Double, duration: Double, pack: String, onset: [String]? = nil, nucleus: String? = nil,
                coda: [String]? = nil, lyricVowel: String? = nil, first: Bool = true, last: Bool = true) {
        self.start = start; self.duration = duration; self.pack = pack; self.onset = onset; self.nucleus = nucleus
        self.coda = coda; self.lyricVowel = lyricVowel; self.first = first; self.last = last
    }

    enum CodingKeys: String, CodingKey {
        case start, duration, pack, onset, nucleus, coda, first, last
        case lyricVowel = "lyric_vowel"
    }

    // a single key is written as a string, a cluster as an array, as the tier stores them
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(duration, forKey: .duration)
        try c.encode(pack, forKey: .pack)
        func keys(_ k: [String]?, _ key: CodingKeys) throws {
            guard let k, !k.isEmpty else { return }
            if k.count == 1 { try c.encode(k[0], forKey: key) } else { try c.encode(k, forKey: key) }
        }
        try keys(onset, .onset)
        try c.encodeIfPresent(nucleus, forKey: .nucleus)
        try keys(coda, .coda)
        try c.encodeIfPresent(lyricVowel, forKey: .lyricVowel)
        try c.encode(first, forKey: .first)
        try c.encode(last, forKey: .last)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Double.self, forKey: .start)
        duration = try c.decode(Double.self, forKey: .duration)
        pack = try c.decode(String.self, forKey: .pack)
        func keys(_ key: CodingKeys) -> [String]? {
            if let s = try? c.decode(String.self, forKey: key) { return [s] }
            return try? c.decode([String].self, forKey: key)
        }
        onset = keys(.onset)
        nucleus = try c.decodeIfPresent(String.self, forKey: .nucleus)
        coda = keys(.coda)
        lyricVowel = try c.decodeIfPresent(String.self, forKey: .lyricVowel)
        first = try c.decodeIfPresent(Bool.self, forKey: .first) ?? true
        last = try c.decodeIfPresent(Bool.self, forKey: .last) ?? true
    }
}

/// A consonant event placed by hand: a burst (one frame of noise), a closure (voicing and noise off for
/// `dur`) or a voice-onset delay (voicing off and aspiration for `dur`, from `t`).
public struct VocalEvent: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable { case burst, closure, vot }
    public var t: Double
    public var kind: Kind
    public var dur: Double?
    public var level: Double?

    public init(t: Double, kind: Kind, dur: Double? = nil, level: Double? = nil) {
        self.t = t; self.kind = kind; self.dur = dur; self.level = level
    }

    /// The length the event has when none is given, seconds.
    public static func defaultDur(_ k: Kind) -> Double {
        switch k { case .burst: return 0.01; case .closure: return 0.06; case .vot: return 0.05 }
    }
    /// The level it has when none is given (0–1).
    public static func defaultLevel(_ k: Kind) -> Double {
        switch k { case .burst: return 0.9; case .closure: return 0; case .vot: return 0.6 }
    }
    public var length: Double { max(dur ?? Self.defaultDur(kind), 0.005) }
    public var strength: Double { min(max(level ?? Self.defaultLevel(kind), 0), 1) }
}
