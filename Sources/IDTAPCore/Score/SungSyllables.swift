// SungSyllables — what the Klatt voice sings for each trajectory of a vocal track, from the syllable tier:
// the vowel, the consonant at the start of the syllable (onset), the consonant at its end (coda), and,
// where a pack has measured recipes, the vowel's formant movement across the syllable.
//
// Consonants come from the pack's IPA: the manner and place of each symbol give a gesture (closure,
// burst, frication, murmur, aspiration) and a formant locus; textbook values (Klatt 1980; Stevens 1998),
// not measurements. Where a pack has recipes measured by the two-pass Klatt estimator on labelled
// syllables (Recipes/<pack>.recipes.json; Cantonese so far), the measured voice-onset time, locus and
// settling time replace the textbook ones, and the vowel follows the measured formant track of its
// final, so diphthongs glide (aai) and nasal finals close (aan).

import Foundation
import IDTAPScore

/// What one trajectory of a vocal track sings.
struct SungTrajectory {
    var vowel: Int32?
    var onset: ScoreConsonant?
    var coda: ScoreConsonant?
    /// The syllable's formant track (three rows F1…F3, each `points` long) and where this trajectory
    /// sits in the syllable, for sampling it.
    var track: [[Float]]?
    var offset = 0.0          // seconds from the syllable's start to this trajectory's start
    var syllableDuration = 0.0
}

/// Recipes measured for a pack (bundled JSON), or nil.
struct SynthRecipes {
    let finals: [String: [[Float]]]                       // final key → F1…F3 tracks (11 points)
    let onsets: [String: (vot: Float, locus: [Float], settle: Float)]

    private static let cache = Cache()
    private final class Cache: @unchecked Sendable {
        private var store: [String: SynthRecipes?] = [:]
        private let lock = NSLock()
        func get(_ id: String) -> SynthRecipes? {
            lock.lock(); defer { lock.unlock() }
            if let hit = store[id] { return hit }
            let r = SynthRecipes.load(id)
            store[id] = r
            return r
        }
    }

    static func named(_ pack: String) -> SynthRecipes? { cache.get(pack) }

    private static func load(_ id: String) -> SynthRecipes? {
        guard let url = Bundle.module.url(forResource: id + ".recipes", withExtension: "json", subdirectory: "Recipes"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var finals: [String: [[Float]]] = [:]
        for (k, v) in root["finals"] as? [String: [String: Any]] ?? [:] {
            guard let f = v["F"] as? [[Double]], f.count >= 3, f[0].count >= 2 else { continue }
            finals[k] = f.prefix(3).map { $0.map(Float.init) }
        }
        var onsets: [String: (vot: Float, locus: [Float], settle: Float)] = [:]
        for (k, v) in root["onsets"] as? [String: [String: Any]] ?? [:] {
            guard let locus = v["locus"] as? [Double], locus.count >= 3 else { continue }
            onsets[k] = (Float((v["pre_ms"] as? Double ?? 0) / 1000), locus.prefix(3).map(Float.init),
                         Float((v["settle_ms"] as? Double ?? 50) / 1000))
        }
        return SynthRecipes(finals: finals, onsets: onsets)
    }
}

enum SungSyllables {

    // MARK: Consonants from IPA

    private struct Place { let locus: [Float]; let noiseHz: Float; let noiseBw: Float }
    private static let labial = Place(locus: [250, 950, 2300], noiseHz: 1500, noiseBw: 3000)
    private static let dental = Place(locus: [250, 1700, 2700], noiseHz: 4500, noiseBw: 2500)
    private static let retroflex = Place(locus: [250, 1500, 2200], noiseHz: 3000, noiseBw: 1800)
    private static let palatal = Place(locus: [250, 2100, 2900], noiseHz: 3200, noiseBw: 1500)
    private static let velar = Place(locus: [250, 1900, 2400], noiseHz: 2200, noiseBw: 1200)
    private static let uvular = Place(locus: [300, 1100, 2400], noiseHz: 1400, noiseBw: 1000)

    private enum Manner { case stop, nasal, fricative, affricate, approximant, tap, aspirate }

    /// (manner, voiced, place, frication level) of a base IPA consonant.
    private static let base: [String: (Manner, Bool, Place, Float)] = [
        "p": (.stop, false, labial, 0.5), "b": (.stop, true, labial, 0.4),
        "t": (.stop, false, dental, 0.7), "d": (.stop, true, dental, 0.5),
        "ʈ": (.stop, false, retroflex, 0.7), "ɖ": (.stop, true, retroflex, 0.5),
        "c": (.affricate, false, palatal, 0.8), "ɟ": (.affricate, true, palatal, 0.6),
        "k": (.stop, false, velar, 0.7), "g": (.stop, true, velar, 0.5),
        "q": (.stop, false, uvular, 0.7),
        "m": (.nasal, true, labial, 0), "n": (.nasal, true, dental, 0), "ɳ": (.nasal, true, retroflex, 0),
        "ɲ": (.nasal, true, palatal, 0), "ŋ": (.nasal, true, velar, 0),
        "f": (.fricative, false, Place(locus: [300, 1000, 2400], noiseHz: 7000, noiseBw: 6000), 0.3),
        "v": (.fricative, true, Place(locus: [300, 1000, 2400], noiseHz: 7000, noiseBw: 6000), 0.2),
        "s": (.fricative, false, Place(locus: [300, 1700, 2700], noiseHz: 6500, noiseBw: 2500), 1.0),
        "z": (.fricative, true, Place(locus: [300, 1700, 2700], noiseHz: 6500, noiseBw: 2500), 0.7),
        "ʃ": (.fricative, false, Place(locus: [300, 1900, 2500], noiseHz: 3200, noiseBw: 1500), 1.0),
        "ʒ": (.fricative, true, Place(locus: [300, 1900, 2500], noiseHz: 3200, noiseBw: 1500), 0.7),
        "ʂ": (.fricative, false, Place(locus: [300, 1700, 2300], noiseHz: 2800, noiseBw: 1500), 1.0),
        "x": (.fricative, false, Place(locus: [300, 1800, 2400], noiseHz: 1800, noiseBw: 1200), 0.6),
        "ɣ": (.fricative, true, Place(locus: [300, 1800, 2400], noiseHz: 1800, noiseBw: 1200), 0.4),
        "h": (.aspirate, false, velar, 0), "ħ": (.aspirate, false, velar, 0), "ɦ": (.aspirate, true, velar, 0),
        "l": (.approximant, true, Place(locus: [350, 1200, 2800], noiseHz: 0, noiseBw: 0), 0),
        "j": (.approximant, true, Place(locus: [280, 2300, 3000], noiseHz: 0, noiseBw: 0), 0),
        "w": (.approximant, true, Place(locus: [300, 800, 2300], noiseHz: 0, noiseBw: 0), 0),
        "ʋ": (.approximant, true, Place(locus: [330, 1100, 2400], noiseHz: 0, noiseBw: 0), 0),
        "ʕ": (.approximant, true, Place(locus: [600, 1200, 2400], noiseHz: 0, noiseBw: 0), 0),
        "ɾ": (.tap, true, Place(locus: [350, 1400, 2000], noiseHz: 0, noiseBw: 0), 0),
        "ɽ": (.tap, true, Place(locus: [350, 1400, 1900], noiseHz: 0, noiseBw: 0), 0),
        "r": (.tap, true, Place(locus: [350, 1400, 2000], noiseHz: 0, noiseBw: 0), 0),
    ]

    /// The gesture for a consonant written in IPA (one segment, with its diacritics), or nil when the
    /// symbol is not one the voice can sing (a glottal stop, an offglide such as i̯).
    static func consonant(ipa: String, coda: Bool = false) -> ScoreConsonant? {
        // decomposed, so a combining mark (the dental bridge, the tie bar) is its own scalar
        let scalars = Array(ipa.decomposedStringWithCanonicalMapping.unicodeScalars)
        if scalars.contains(where: { $0 == "\u{032F}" }) { return nil }            // non-syllabic: an offglide, a vowel
        let letters = scalars.filter { base[String($0)] != nil }.map { String($0) }
        guard let first = letters.first, let entry = base[first] else { return nil }
        var manner = entry.0, place = entry.2, gain = entry.3
        let voiced = entry.1
        // t͡s, t͡ʃ, d͡ʒ …: a stop released into the fricative's noise
        if letters.count >= 2, manner == .stop, let (m2, _, p2, g2) = base[letters[1]], m2 == .fricative {
            manner = .affricate; place = p2; gain = g2
        }
        let aspirated = scalars.contains("ʰ"), breathy = scalars.contains("ʱ")
        var locus = place.locus
        if scalars.contains("ʷ") { locus[1] = 900 }                                  // labialised: F2 pulled down
        let c: ScoreConsonant
        switch manner {
        case .stop:
            c = ScoreConsonant(kind: .stop, voiced: voiced, locus: locus, noiseHz: place.noiseHz, noiseBw: place.noiseBw,
                               noiseGain: gain, hold: coda ? 0.05 : (voiced ? 0.055 : 0.075),
                               vot: aspirated ? 0.06 : (breathy ? 0.05 : (voiced ? 0 : 0.012)), transition: 0.05)
        case .affricate:
            c = ScoreConsonant(kind: .affricate, voiced: voiced, locus: locus, noiseHz: place.noiseHz, noiseBw: place.noiseBw,
                               noiseGain: gain, hold: 0.04, vot: aspirated ? 0.05 : (breathy ? 0.04 : 0), transition: 0.05)
        case .nasal:
            c = ScoreConsonant(kind: .nasal, voiced: true, locus: locus, hold: coda ? 0.09 : 0.07, transition: 0.04)
        case .fricative:
            c = ScoreConsonant(kind: .fricative, voiced: voiced, locus: locus, noiseHz: place.noiseHz, noiseBw: place.noiseBw,
                               noiseGain: gain, hold: voiced ? 0.07 : 0.1, transition: 0.05)
        case .approximant:
            c = ScoreConsonant(kind: .approximant, voiced: true, locus: locus, hold: 0.05, transition: 0.08)
        case .tap:
            c = ScoreConsonant(kind: .tap, voiced: true, locus: locus, hold: first == "r" ? 0.05 : 0.025, transition: 0.04)
        case .aspirate:
            c = ScoreConsonant(kind: .aspirate, voiced: voiced, locus: [0, 0, 0], hold: 0.07, transition: 0.03)
        }
        return c
    }

    /// The onset (first key of a cluster) or coda (last key) consonant of a syllable, with the pack's
    /// measured recipe laid over the textbook gesture where there is one.
    static func consonant(of syl: Syllable, pack: PhonemePack, recipes: SynthRecipes?, coda: Bool) -> ScoreConsonant? {
        guard let key = (coda ? syl.coda : syl.onset)?.head(onset: !coda),
              let ipa = (coda ? pack.codas : pack.consonants)[key]?["ipa"]?.stringValue,
              var c = consonant(ipa: ipa, coda: coda) else { return nil }
        if !coda, let m = recipes?.onsets[key] {
            c.locus = c.kind == .aspirate ? c.locus : m.locus
            c.transition = min(0.12, max(0.04, m.settle))
            switch c.kind {
            case .stop, .affricate: c.vot = min(0.12, m.vot)
            case .fricative: if m.vot > 0.03 { c.hold = min(0.14, m.vot) }
            default: break
            }
        }
        return c
    }

    // MARK: The tier

    /// trajectory uniqueId → what it sings, for every sounding trajectory of the main string a syllable
    /// covers. A syllable holds from its anchor trajectory to the next syllable's anchor, the next
    /// silence, or the end of the phrase; its onset sits on its first trajectory and its coda on its
    /// last. Sounding trajectories between a silence and the next syllable keep the vowel only.
    static func tier(_ piece: Piece, track t: Int) -> [String: SungTrajectory] {
        guard piece.phraseGrid.indices.contains(t),
              let pack = PhonemePack.named(TranscriptionSystem.phonology(piece.system)) else { return [:] }
        let recipes = SynthRecipes.named(pack.id)
        var out: [String: SungTrajectory] = [:]
        for phrase in piece.phraseGrid[t] {
            guard let syllables = phrase.syllables, !syllables.isEmpty, let main = phrase.trajectoryGrid.first else { continue }
            var at: [String: Int] = [:]
            for (i, traj) in main.enumerated() { at[traj.uniqueId] = i }
            let anchored = syllables.compactMap { s in at[s.anchorTraj].map { (idx: $0, syl: s) } }.sorted { $0.idx < $1.idx }
            for (k, a) in anchored.enumerated() {
                let vowel = ScoreBuilder.vowelIndex(of: a.syl, pack: pack)
                let onset = consonant(of: a.syl, pack: pack, recipes: recipes, coda: false)
                let coda = consonant(of: a.syl, pack: pack, recipes: recipes, coda: true)
                if vowel == nil, onset == nil, coda == nil { continue }
                let end = k + 1 < anchored.count ? anchored[k + 1].idx : main.count
                // the syllable proper: up to the first silence
                var last = a.idx
                while last + 1 < end, main[last + 1].id != 12 { last += 1 }
                guard main[a.idx].id != 12 else { continue }
                let duration = main[a.idx...last].reduce(0.0) { $0 + $1.durTot }
                let track = PhonemePack.finalKey(a.syl).flatMap { recipes?.finals[$0] }
                var offset = 0.0
                for i in a.idx..<end where main[i].id != 12 {
                    var s = SungTrajectory(vowel: vowel)
                    if i <= last {
                        s.onset = onset; s.coda = coda          // the engine times them on the syllable's clock
                        s.track = track; s.offset = offset; s.syllableDuration = duration
                        offset += main[i].durTot
                    } else if let track {
                        // after a breath inside the syllable: the vowel's steady quality
                        s.track = track.map { [$0[$0.count / 2]] }
                    }
                    out[main[i].uniqueId] = s
                }
            }
        }
        return out
    }

    /// A measured final's formant track laid over a sung syllable of `duration` seconds: the recipe
    /// was measured on a spoken syllable, so its opening (the first third) and its close (the second
    /// half: the offglide or the nasal) keep their spoken lengths at most, and the middle stretches.
    /// Returns F1…F3 at time `t` from the syllable's start.
    static func formants(_ track: [[Float]], at t: Double, of duration: Double) -> [Float] {
        let n = track[0].count
        guard n > 1, duration > 0 else { return track.map { $0[0] } }
        let head = min(0.12, 0.3 * duration), tail = min(0.2, 0.5 * duration)
        let a = Double(n - 1) * 0.3, b = Double(n - 1) * 0.5          // recipe positions where the middle begins and ends
        let x: Double
        if t <= head { x = head > 0 ? t / head * a : a }
        else if t >= duration - tail { x = b + (tail > 0 ? (t - (duration - tail)) / tail : 1) * (Double(n - 1) - b) }
        else { x = a + (t - head) / max(1e-9, duration - tail - head) * (b - a) }
        let xc = min(Double(n - 1), max(0, x)), i = Int(xc), j = min(n - 1, i + 1), f = Float(xc - Double(i))
        return track.map { $0[i] * (1 - f) + $0[j] * f }
    }

    /// The formant points of one trajectory (three floats per point, every 10 ms), or nil.
    static func formantPoints(_ s: SungTrajectory, duration: Double) -> [Float]? {
        guard let track = s.track else { return nil }
        if track[0].count == 1 { return track.map { $0[0] } }
        let count = max(2, Int((duration / 0.01).rounded()) + 1)
        var out: [Float] = []
        out.reserveCapacity(count * 3)
        for k in 0..<count {
            let t = s.offset + duration * Double(k) / Double(count - 1)
            out.append(contentsOf: formants(track, at: t, of: s.syllableDuration))
        }
        return out
    }
}
