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

    public init(f0: [Double], gain: [Double], spans: [VocalSpan], female: Bool = false, seed: Int = 0) {
        self.f0 = f0; self.gain = gain; self.spans = spans; self.female = female; self.seed = seed
    }

    /// The vowel labels behind `ScoreSegment.vowel`, by index: the transcription's own letters, then
    /// IPA monophthongs (`ipa:<symbol>`), which the voice's front end reads directly.
    public static let vowelNames = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]
    public static let ipaVowelNames = ["ipa:i", "ipa:ɪ", "ipa:e", "ipa:ɛ", "ipa:æ", "ipa:a", "ipa:ɐ", "ipa:ɑ", "ipa:ɔ",
                                       "ipa:o", "ipa:ʊ", "ipa:u", "ipa:y", "ipa:œ", "ipa:ɵ", "ipa:ə"]
    public static let allVowelNames = vowelNames + ipaVowelNames

    /// Number of frames for a track of `duration` seconds (the Python client's rule).
    public static func frameCount(duration: Double) -> Int {
        max(Int((duration * frameRate).rounded(.up)) + 1, 2)
    }

    /// The frames a sounding stretch [start, end] covers.
    public static func frames(start: Double, end: Double, count: Int) -> ClosedRange<Int>? {
        let hop = 1 / frameRate
        let k0 = max(Int((start / hop - 1e-9).rounded(.up)), 0)
        let k1 = min(Int((end / hop + 1e-9).rounded(.down)), count - 1)
        return k0 <= k1 ? k0...k1 : nil
    }

    /// A track from a string's segments alone: pitch and gain from their control points, the vowel
    /// from `ScoreSegment.vowel`, no consonants. For scores that were not built from a Piece.
    public init(segments: [ScoreSegment], duration: Double, female: Bool, seed: Int) {
        let end = max(duration, segments.last.map { $0.end } ?? 0)
        let n = Self.frameCount(duration: end)
        var f0 = [Double](repeating: 0, count: n), gain = [Double](repeating: 0, count: n)
        var spans: [VocalSpan] = []
        for seg in segments where !seg.silent && seg.duration > 0 && seg.logFreq.count >= 2 {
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
                f0[k] = exp2(at(seg.logFreq))
                gain[k] = (seg.gain?.count ?? 0) >= 2 ? at(seg.gain!) : 1
            }
        }
        self.init(f0: f0, gain: gain, spans: spans, female: female, seed: seed)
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
