// Trajectory — archetypal motion from pitch to pitch, and the 13 shape functions that draw it.
//
// Ported from `src/ts/model/trajectory.ts`. `compute(x)` must be bit-for-bit with trajectory.ts
// (446-620): the canvas draws from it, the synth reads its frequency contour from it, and the
// score builder samples it. Everything happens in log2 space so linear interpolation is
// geometric in Hz.

import Foundation

public enum Instrument: String, Equatable, Sendable, CaseIterable {
    case sitar = "Sitar"
    case sarangi = "Sarangi"
    case vocalM = "Vocal (M)"
    case vocalF = "Vocal (F)"
    case bansuri = "Bansuri"
    case esraj = "Esraj"
    case rabab = "Rabab"
    case santoor = "Santoor"
    case sarod = "Sarod"
    case shehnai = "Shehnai"
    case surbahar = "Surbahar"
    case veenaSaraswati = "Veena (Saraswati)"
    case veenaVichitra = "Veena (Vichitra)"
    case veenaRudraBin = "Veena (Rudra Bin)"
    case violin = "Violin"
    case harmonium = "Harmonium"

    public var isVocal: Bool { self == .vocalM || self == .vocalF }
    /// Sitar and Sarangi are the two the model treats as polyphonic (a synchronised 2nd string).
    public var isPolyphonic: Bool { self == .sitar || self == .sarangi }
}

public extension Instrument {
    /// The trajectory shapes the editor offers for this instrument (piece.ts `possibleTrajs`).
    /// The web lists them as tile indices in which 12 stands for id 13, because id 12 is
    /// silence; these are the real ids. Only the plucked instruments get the krintin family.
    var possibleTrajectoryIDs: [Int] {
        switch self {
        case .vocalM, .vocalF, .bansuri, .sarangi, .violin: return [0, 1, 2, 3, 4, 5, 6, 13]
        case .harmonium: return [0, 13]
        default: return [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13]
        }
    }
}

/// Vibrato parameters (idtap-contract PROP-6, v2). Units on the wire are log2, as `logFreqs`;
/// the UI shows cents (1 log2 = 1200 c, so the default 0.05 is 60 c peak-to-peak).
public struct VibratoObject: Equatable, Sendable {
    /// Oscillation rate in Hz, independent of `durTot`.
    public var rate: Double
    /// Peak-to-peak excursion (log2) at x = 0.
    public var extentStart: Double
    /// Peak-to-peak excursion (log2) at x = 1; linear in x between.
    public var extentEnd: Double
    /// Centre offset (log2) from `logFreqs[0]`, clamped to ±half the local extent when drawn.
    public var vertOffset: Double
    /// Phase at x = 0 in radians; v1's `initUp` heals to π (up) or 0 (down).
    public var phase: Double

    public init(rate: Double = 5.5, extentStart: Double = 0.05, extentEnd: Double = 0.05,
                vertOffset: Double = 0, phase: Double = .pi) {
        self.rate = rate
        self.extentStart = extentStart
        self.extentEnd = extentEnd
        self.vertOffset = vertOffset
        self.phase = phase
    }

    /// v1 is detected by the presence of `periods` and healed losslessly (`Trajectory.healVibObj`
    /// in the reference): `rate = periods / durTot` keeps the cycle count exactly, equal extents
    /// and a phase in {0, π} make the v2 curve term-for-term the v1 curve. The old sliders stored
    /// strings ("3.5", "0.055") as often as numbers, so every v1 field is coerced like `Number()`.
    public static func fromJSON(_ obj: JSONValue, durTot: Double = 1.0) -> VibratoObject {
        if obj["periods"] != nil {
            let extent = numeric(obj["extent"]) ?? 0.05
            return VibratoObject(rate: (numeric(obj["periods"]) ?? 8) / durTot,
                                 extentStart: extent,
                                 extentEnd: extent,
                                 vertOffset: numeric(obj["vertOffset"]) ?? 0,
                                 phase: truthy(obj["initUp"]) ? .pi : 0)
        }
        return VibratoObject(rate: numeric(obj["rate"]) ?? 5.5,
                             extentStart: numeric(obj["extentStart"]) ?? 0.05,
                             extentEnd: numeric(obj["extentEnd"]) ?? 0.05,
                             vertOffset: numeric(obj["vertOffset"]) ?? 0,
                             phase: numeric(obj["phase"]) ?? .pi)
    }

    /// JavaScript `Number()` on a number or a string; nil for anything else.
    private static func numeric(_ v: JSONValue?) -> Double? {
        switch v {
        case .number(let d)?: return d
        case .string(let s)?:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? 0 : Double(t)
        default: return nil
        }
    }

    /// JavaScript truthiness, for a legacy `initUp` that may have been stored as anything.
    private static func truthy(_ v: JSONValue?) -> Bool {
        switch v {
        case .bool(let b)?: return b
        case .number(let d)?: return d != 0 && !d.isNaN
        case .string(let s)?: return !s.isEmpty
        default: return false
        }
    }

    public func toJSON() -> JSONValue {
        .object(["rate": .number(rate), "extentStart": .number(extentStart),
                 "extentEnd": .number(extentEnd), "vertOffset": .number(vertOffset),
                 "phase": .number(phase)])
    }
}

public struct Trajectory: Equatable, Sendable {

    public static let names = [
        "Fixed", "Bend: Simple", "Bend: Sloped Start", "Bend: Sloped End", "Bend: Ladle",
        "Bend: Reverse Ladle", "Bend: Simple Multiple", "Krintin", "Krintin Slide",
        "Krintin Slide Hammer", "Dense Krintin Slide Hammer", "Slide", "Silent", "Vibrato",
    ]

    // Consonant/vowel transliteration tables, index-aligned.
    public static let cIsos = ["ka", "kha", "ga", "gha", "ṅa", "ca", "cha", "ja", "jha", "ña",
                               "ṭa", "ṭha", "ḍa", "ḍha", "na", "ta", "tha", "da", "dha", "na",
                               "pa", "pha", "ba", "bha", "ma", "ya", "ra", "la", "va", "śa",
                               "ṣa", "sa", "ha"]
    public static let cIpas = ["k", "kʰ", "g", "gʱ", "ŋ", "c", "cʰ", "ɟ", "ɟʱ", "ɲ", "ʈ",
                               "ʈʰ", "ɖ", "ɖʱ", "n", "t", "tʰ", "d", "dʱ", "n̪", "p", "pʰ", "b",
                               "bʱ", "m", "j", "r", "l", "v", "ʃ", "ʂ", "s", "h"]
    public static let cHindis = ["क", "ख", "ग", "घ", "ङ", "च", "छ", "ज", "झ", "ञ", "ट",
                                 "ठ", "ड", "ढ", "न", "त", "थ", "द", "ध", "न", "प", "फ़", "ब",
                                 "भ", "म", "य", "र", "ल", "व", "श", "ष", "स", "ह"]
    public static let cEngTrans = ["k", "kh", "g", "gh", "ṅ", "c", "ch", "j", "jh", "ñ", "ṭ",
                                   "ṭh", "ḍ", "ḍh", "n", "t", "th", "d", "dh", "n", "p", "ph",
                                   "b", "bh", "m", "y", "r", "l", "v", "ś", "ṣ", "s", "h"]
    public static let vIsos = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]
    public static let vIpas = ["ə", "aː", "ɪ", "iː", "ʊ", "uː", "eː", "ɛː", "oː", "ɔː", "_"]
    public static let vHindis = ["अ", "आ", "इ", "ई", "उ", "ऊ", "ए", "ऐ", "ओ", "औ", "_"]
    public static let vEngTrans = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]

    public var id: Int
    public var pitches: [Pitch]
    public var durTot: Double
    public var durArray: [Double]?
    public var slope: Double
    public var articulations: [String: Articulation]
    public var vibObj: VibratoObject
    public var instrumentation: Instrument
    public var fundID12: Double?
    public var vowel: String?
    public var vowelIpa: String?
    public var vowelHindi: String?
    public var vowelEngTrans: String?
    public var startConsonant: String?
    public var startConsonantHindi: String?
    public var startConsonantIpa: String?
    public var startConsonantEngTrans: String?
    public var endConsonant: String?
    public var endConsonantHindi: String?
    public var endConsonantIpa: String?
    public var endConsonantEngTrans: String?
    public var groupId: String?
    public var automation: Automation?
    public var uniqueId: String
    public var tags: [String]
    /// Assigned by the owning Phrase, not by the wire (`Phrase.assignStartTimes` / `reset`).
    public var startTime: Double?
    public var num: Int?
    public var phraseIdx: Int?
    public var extra: [String: JSONValue]

    public init(id: Int = 0,
                pitches: [Pitch] = [Pitch()],
                durTot: Double = 1.0,
                durArray: [Double]? = nil,
                slope: Double? = nil,
                articulations: [String: Articulation]? = nil,
                num: Int? = nil,
                fundID12: Double? = nil,
                vibObj: VibratoObject? = nil,
                instrumentation: Instrument = .sitar,
                vowel: String? = nil,
                vowelIpa: String? = nil,
                vowelHindi: String? = nil,
                vowelEngTrans: String? = nil,
                startConsonant: String? = nil,
                startConsonantHindi: String? = nil,
                startConsonantIpa: String? = nil,
                startConsonantEngTrans: String? = nil,
                endConsonant: String? = nil,
                endConsonantHindi: String? = nil,
                endConsonantIpa: String? = nil,
                endConsonantEngTrans: String? = nil,
                groupId: String? = nil,
                automation: Automation? = nil,
                uniqueId: String? = nil,
                tags: [String]? = nil,
                startTime: Double? = nil,
                extra: [String: JSONValue] = [:]) {
        self.id = id
        self.pitches = pitches
        self.durTot = durTot
        self.durArray = durArray
        self.slope = slope ?? 2
        self.vibObj = vibObj ?? VibratoObject()
        self.instrumentation = instrumentation
        self.num = num
        self.startTime = startTime
        self.fundID12 = fundID12
        self.vowel = vowel
        self.vowelIpa = vowelIpa
        self.vowelHindi = vowelHindi
        self.vowelEngTrans = vowelEngTrans
        self.startConsonant = startConsonant
        self.startConsonantHindi = startConsonantHindi
        self.startConsonantIpa = startConsonantIpa
        self.startConsonantEngTrans = startConsonantEngTrans
        self.endConsonant = endConsonant
        self.endConsonantHindi = endConsonantHindi
        self.endConsonantIpa = endConsonantIpa
        self.endConsonantEngTrans = endConsonantEngTrans
        self.groupId = groupId
        self.uniqueId = uniqueId ?? UUID().uuidString
        self.tags = tags ?? []
        self.extra = extra

        // A sitar trajectory with no articulations at all gets a pluck at its start.
        if let articulations {
            self.articulations = articulations
        } else {
            self.articulations = instrumentation == .sitar
                ? ["0.00": Articulation(name: "pluck", stroke: "d")]
                : [:]
        }

        if let automation {
            self.automation = automation
        } else if id == 12 {
            self.automation = nil
        } else {
            self.automation = Automation()
        }

        if let startConsonant {
            self.articulations["0.00"] = Articulation(name: "consonant", stroke: startConsonant,
                                                      hindi: startConsonantHindi, ipa: startConsonantIpa)
        }
        if let endConsonant {
            self.articulations["1.00"] = Articulation(name: "consonant", stroke: endConsonant,
                                                      hindi: endConsonantHindi, ipa: endConsonantIpa)
        }

        applyIdDefaults()
        dropZeroDurations()

        // Vocal parts are not plucked.
        if instrumentation.isVocal {
            for (k, a) in self.articulations where a.name == "pluck" {
                self.articulations.removeValue(forKey: k)
            }
        }

        convertCIsoToHindiAndIpa()

        // Legacy key normalisation: an articulation at "0" is the same as one at "0.00".
        if let zero = self.articulations["0"] {
            self.articulations["0.00"] = zero
            self.articulations.removeValue(forKey: "0")
        }
    }

    // MARK: - Derived

    public var freqs: [Double] { pitches.map(\.frequency) }
    public var logFreqs: [Double] { pitches.map { log2($0.frequency) } }
    public var name: String { Trajectory.names.indices.contains(id) ? Trajectory.names[id] : "Fixed" }
    public var sloped: Bool { (2...5).contains(id) }
    public var minLogFreq: Double { logFreqs.min() ?? 0 }
    public var maxLogFreq: Double { logFreqs.max() ?? 0 }
    public var endTime: Double? { startTime.map { $0 + durTot } }

    // MARK: - Construction-time defaults

    /// The per-id default `durArray` and the articulations the shape implies. Ported verbatim
    /// from the constructor's tail (trajectory.ts:280-345) — the articulation keys are the
    /// JavaScript string form of the cumulative start times, which is why `jsNumberString`
    /// exists.
    private mutating func applyIdDefaults() {
        let lfCount = pitches.count
        if id < 4 {
            durArray = [1]
        } else if durArray == nil && id == 4 {
            durArray = [1.0 / 3, 2.0 / 3]
        } else if durArray == nil && id == 5 {
            durArray = [2.0 / 3, 1.0 / 3]
        } else if durArray == nil && id == 6 {
            let n = Swift.max(lfCount - 1, 1)
            durArray = Array(repeating: 1.0 / Double(n), count: n)
        } else if id == 7 {
            if durArray == nil { durArray = [0.2, 0.8] }
            let starts = getStarts(durArray!)
            if starts.count > 1 {
                let lf = logFreqs
                let up = lf.count > 1 && lf[1] >= lf[0]
                articulations[jsNumberString(starts[1])] = Articulation(name: up ? "hammer-on" : "hammer-off")
            }
        } else if id == 8 {
            if durArray == nil { durArray = [1.0 / 3, 1.0 / 3, 1.0 / 3] }
            let starts = getStarts(durArray!)
            setArticulation(starts, 1, "hammer-off")
            setArticulation(starts, 2, "slide")
        } else if id == 9 {
            if durArray == nil { durArray = [0.25, 0.25, 0.25, 0.25] }
            let starts = getStarts(durArray!)
            setArticulation(starts, 1, "hammer-off")
            setArticulation(starts, 2, "slide")
            setArticulation(starts, 3, "hammer-on")
        } else if id == 10 {
            if durArray == nil { durArray = Array(repeating: 1.0 / 6, count: 6) }
            let starts = getStarts(durArray!)
            setArticulation(starts, 1, "slide")
            setArticulation(starts, 2, "hammer-on")
            setArticulation(starts, 3, "hammer-off")
            setArticulation(starts, 4, "slide")
            setArticulation(starts, 5, "hammer-on")
        } else if id == 11 {
            if durArray == nil || durArray!.count == 1 { durArray = [0.5, 0.5] }
            let starts = getStarts(durArray!)
            setArticulation(starts, 1, "slide")
        }
    }

    private mutating func setArticulation(_ starts: [Double], _ idx: Int, _ name: String) {
        guard starts.indices.contains(idx) else { return }
        articulations[jsNumberString(starts[idx])] = Articulation(name: name)
    }

    /// A zero-length segment drops both the duration and the pitch it led to. The TS loop is a
    /// `forEach` over the array it is splicing, so the index always advances — replicated here
    /// because skipping an element after a removal is observable.
    private mutating func dropZeroDurations() {
        guard durArray != nil else { return }
        var idx = 0
        while idx < durArray!.count {
            if durArray![idx] == 0 {
                durArray!.remove(at: idx)
                if pitches.indices.contains(idx + 1) { pitches.remove(at: idx + 1) }
            }
            idx += 1
        }
    }

    /// Fills in the Devanagari / IPA / English spellings for whatever ISO-15919 consonants and
    /// vowels are present, without overwriting anything already set.
    public mutating func convertCIsoToHindiAndIpa() {
        for (key, art) in articulations where art.name == "consonant" {
            guard let stroke = art.stroke, let idx = Trajectory.cIsos.firstIndex(of: stroke) else { continue }
            var a = art
            if a.hindi == nil { a.hindi = Trajectory.cHindis[idx] }
            if a.ipa == nil { a.ipa = Trajectory.cIpas[idx] }
            if a.engTrans == nil { a.engTrans = Trajectory.cEngTrans[idx] }
            articulations[key] = a
        }
        if let c = startConsonant, let idx = Trajectory.cIsos.firstIndex(of: c) {
            if startConsonantHindi == nil { startConsonantHindi = Trajectory.cHindis[idx] }
            if startConsonantIpa == nil { startConsonantIpa = Trajectory.cIpas[idx] }
            if startConsonantEngTrans == nil { startConsonantEngTrans = Trajectory.cEngTrans[idx] }
        }
        if let c = endConsonant, let idx = Trajectory.cIsos.firstIndex(of: c) {
            if endConsonantHindi == nil { endConsonantHindi = Trajectory.cHindis[idx] }
            if endConsonantIpa == nil { endConsonantIpa = Trajectory.cIpas[idx] }
            if endConsonantEngTrans == nil { endConsonantEngTrans = Trajectory.cEngTrans[idx] }
        }
        if let v = vowel, let idx = Trajectory.vIsos.firstIndex(of: v) {
            if vowelHindi == nil { vowelHindi = Trajectory.vHindis[idx] }
            if vowelIpa == nil { vowelIpa = Trajectory.vIpas[idx] }
            if vowelEngTrans == nil { vowelEngTrans = Trajectory.vEngTrans[idx] }
        }
    }

    public mutating func updateFundamental(_ fundamental: Double) {
        for i in pitches.indices { pitches[i].fundamental = fundamental }
    }

    // MARK: - compute

    /// Frequency (Hz) at normalised position `x` in [0, 1]; `logScale` returns log2 of it.
    public func compute(_ x: Double, logScale: Bool = false) -> Double {
        let value: Double
        switch id {
        case 0: value = id0(x)
        case 1: value = id1(x)
        case 2: value = id2(x)
        case 3: value = id3(x)
        case 4: value = id4(x)
        case 5: value = id5(x)
        case 6: value = id6(x)
        case 7: value = id7(x)
        case 8: value = id8(x)
        case 9: value = id9(x)
        case 10: value = id10(x)
        case 11: value = id7(x)      // slide shares krintin's step, only the articulation differs
        case 12: value = id12(x)
        case 13: value = id13(x)
        default: value = id0(x)
        }
        return logScale ? log2(value) : value
    }

    private func lf(_ i: Int) -> Double {
        let l = logFreqs
        return l.indices.contains(i) ? l[i] : (l.last ?? 0)
    }

    /// Steady state.
    func id0(_ x: Double) -> Double { pow(2, lf(0)) }

    /// Half-cosine interpolation between two pitches.
    func id1(_ x: Double, _ logFreqs: [Double]? = nil) -> Double {
        let l = logFreqs ?? self.logFreqs
        guard l.count >= 2 else { return pow(2, l.first ?? 0) }
        let piX = (cos(Double.pi * (x + 1)) / 2) + 0.5
        return pow(2, piX * (l[1] - l[0]) + l[0])
    }

    /// Asymptotic approach to the second pitch.
    func id2(_ x: Double, _ logFreqs: [Double]? = nil, _ slope: Double? = nil) -> Double {
        let l = logFreqs ?? self.logFreqs
        guard l.count >= 2 else { return pow(2, l.first ?? 0) }
        let s = slope ?? self.slope
        return pow(2, (l[0] - l[1]) * pow(1 - x, s) + l[1])
    }

    /// Reverse asymptote: departs slowly from the first pitch.
    func id3(_ x: Double, _ logFreqs: [Double]? = nil, _ slope: Double? = nil) -> Double {
        let l = logFreqs ?? self.logFreqs
        guard l.count >= 2 else { return pow(2, l.first ?? 0) }
        let s = slope ?? self.slope
        return pow(2, (l[1] - l[0]) * pow(x, s) + l[0])
    }

    /// Ladle: an asymptotic dip into a half-cosine rise.
    func id4(_ x: Double) -> Double {
        let l = logFreqs
        let da = durArray ?? [1.0 / 3, 2.0 / 3]
        guard l.count >= 3, da.count >= 2, da[0] != 0, da[1] != 0 else { return pow(2, lf(0)) }
        if x < da[0] { return id2(x / da[0], Array(l[0..<2]), slope) }
        return id1((x - da[0]) / da[1], Array(l[1..<3]))
    }

    /// Reverse ladle ("setup"): a half-cosine into a reverse asymptote.
    func id5(_ x: Double) -> Double {
        let l = logFreqs
        // NOTE: trajectory.ts falls back to [1/3, 2/3] here (not [2/3, 1/3]) — the second
        // assignment is dead code behind an `undefined` check that can never fire. Kept as-is.
        let da = durArray ?? [1.0 / 3, 2.0 / 3]
        guard l.count >= 3, da.count >= 2, da[0] != 0, da[1] != 0 else { return pow(2, lf(0)) }
        if x < da[0] { return id1(x / da[0], Array(l[0..<2])) }
        return id3((x - da[0]) / da[1], Array(l[1..<3]), slope)
    }

    /// Yoyo: a chain of half-cosine bends through any number of pitches.
    func id6(_ x: Double) -> Double {
        let l = logFreqs
        guard l.count >= 2 else { return pow(2, lf(0)) }
        let n = l.count - 1
        let da = durArray ?? Array(repeating: 1.0 / Double(n), count: n)
        let starts = getStarts(da)
        let index = findLastIndex(starts, where: { x >= $0 })
        guard index >= 0, index < n, da[index] != 0 else { return pow(2, l[0]) }
        return id1((x - starts[index]) / da[index], Array(l[index...(index + 1)]))
    }

    /// Simple krintin: a step, not a glide.
    func id7(_ x: Double) -> Double {
        let da = durArray ?? [0.5, 0.5]
        guard !da.isEmpty else { return pow(2, lf(0)) }
        return pow(2, x < da[0] ? lf(0) : lf(1))
    }

    func id8(_ x: Double) -> Double { steps(x, defaultDurArray: [1.0 / 3, 1.0 / 3, 1.0 / 3]) }
    func id9(_ x: Double) -> Double { steps(x, defaultDurArray: [0.25, 0.25, 0.25, 0.25]) }

    /// Dense krintin slide hammer. NOTE: trajectory.ts's fallback here is `[...Array(6)].map((_, i) => i / 6)`
    /// — cumulative positions, not durations, which is almost certainly a typo for `fill(1/6)`.
    /// It only fires when durArray is nil, which the constructor prevents, so it is unreachable
    /// in practice; reproduced exactly in case it ever is.
    func id10(_ x: Double) -> Double {
        steps(x, defaultDurArray: (0..<6).map { Double($0) / 6 })
    }

    private func steps(_ x: Double, defaultDurArray: [Double]) -> Double {
        let da = durArray ?? defaultDurArray
        let starts = getStarts(da)
        let index = findLastIndex(starts, where: { x >= $0 })
        guard index >= 0 else { return pow(2, lf(0)) }
        return pow(2, lf(index))
    }

    /// Silent: holds the piece fundamental so the contour stays defined across the gap.
    func id12(_ x: Double) -> Double { fundID12 ?? .nan }

    /// Vibrato v2 (idtap-contract PROP-6), ported term-for-term from trajectory.ts `id13`:
    ///
    ///     P    = rate · durTot            cycles over the trajectory (computed as ≥ 1)
    ///     A(x) = (extentStart + (extentEnd − extentStart) · x) / 2
    ///     core = logFreqs[0] + clamp(vertOffset, ±A(x)) + A(x) · cos(2π P x + phase)
    ///
    /// The curve always attaches at an extreme so the note starts and ends on its notated pitch:
    /// x₁ is the first extreme of the cosine at least a quarter period in, x₂ the last extreme at
    /// least a quarter period before the end. A raised cosine carries logFreqs[0] out to core(x₁)
    /// and core(x₂) back home; both joins are at zero slope, so the attach is smooth for any phase.
    func id13(_ x: Double) -> Double {
        let rate = vibObj.rate, extentStart = vibObj.extentStart, extentEnd = vibObj.extentEnd
        let vertOffset = vibObj.vertOffset, phase = vibObj.phase
        let lf0 = lf(0)
        var P = rate * durTot
        if !(P >= 1) { P = 1 }
        func core(_ xx: Double) -> Double {
            let A = (extentStart + (extentEnd - extentStart) * xx) / 2
            var vo = vertOffset
            if abs(vo) > A { vo = (vo < 0 ? -1 : (vo > 0 ? 1 : 0)) * A }
            return lf0 + vo + A * cos(2 * Double.pi * P * xx + phase)
        }
        // extremes of cos(2π P x + phase) sit at x = (k − phase/π) / (2P), k integer
        let ph = phase / Double.pi
        let k1 = ceil(0.5 + ph)
        let k2 = floor(2 * P - 0.5 + ph)
        let x1 = (k1 - ph) / (2 * P)
        var x2 = (k2 - ph) / (2 * P)
        if x2 < x1 { x2 = x1 }
        let y: Double
        if x <= x1 {
            let end = core(x1)
            y = lf0 + (end - lf0) * (1 - cos(Double.pi * x / x1)) / 2
        } else if x >= x2 {
            let start = core(x2)
            y = start + (lf0 - start) * (1 - cos(Double.pi * (x - x2) / (1 - x2))) / 2
        } else {
            y = core(x)
        }
        return pow(2, y)
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = [
        "id", "pitches", "durTot", "durArray", "slope", "articulations", "startTime", "num",
        "fundID12", "vibObj", "vowel", "startConsonant", "startConsonantHindi",
        "startConsonantIpa", "startConsonantEngTrans", "endConsonant", "endConsonantHindi",
        "endConsonantIpa", "endConsonantEngTrans", "groupId", "automation", "uniqueId",
        "name", "instrumentation", "tags", "vowelIpa", "vowelHindi", "vowelEngTrans",
        "phraseIdx",
    ]

    public static func fromJSON(_ obj: JSONValue,
                                ratios: Ratios? = nil,
                                fundamental: Double? = nil,
                                instrument: Instrument? = nil) -> Trajectory {
        var articulations: [String: Articulation] = [:]
        if let arts = obj.object("articulations") {
            for (k, v) in arts where !v.isNull {
                articulations[k] = Articulation.fromJSON(v)
            }
        }
        // `instrumentation` is stripped from new output; legacy rows still carry it, and the TS
        // loader spreads it straight back into the constructor, so honour it when present.
        // Threaded from the piece's track when loading a document (context wins); the legacy
        // embedded string is the fallback.
        let inst = instrument ?? obj.string("instrumentation").flatMap(Instrument.init(rawValue:)) ?? .sitar
        return Trajectory(
            id: obj.int("id") ?? 0,
            pitches: (obj.array("pitches") ?? []).map { Pitch.fromJSON($0, ratios: ratios, fundamental: fundamental) },
            durTot: obj.double("durTot") ?? 1.0,
            durArray: obj.doubles("durArray"),
            slope: obj.double("slope"),
            articulations: obj["articulations"] == nil ? nil : articulations,
            num: obj.int("num"),
            fundID12: obj.double("fundID12"),
            vibObj: obj["vibObj"].map { VibratoObject.fromJSON($0, durTot: obj.double("durTot") ?? 1.0) },
            instrumentation: inst,
            vowel: obj.string("vowel"),
            vowelIpa: obj.string("vowelIpa"),
            vowelHindi: obj.string("vowelHindi"),
            vowelEngTrans: obj.string("vowelEngTrans"),
            startConsonant: obj.string("startConsonant"),
            startConsonantHindi: obj.string("startConsonantHindi"),
            startConsonantIpa: obj.string("startConsonantIpa"),
            startConsonantEngTrans: obj.string("startConsonantEngTrans"),
            endConsonant: obj.string("endConsonant"),
            endConsonantHindi: obj.string("endConsonantHindi"),
            endConsonantIpa: obj.string("endConsonantIpa"),
            endConsonantEngTrans: obj.string("endConsonantEngTrans"),
            groupId: obj.string("groupId"),
            automation: obj["automation"].map(Automation.fromJSON),
            uniqueId: obj.string("uniqueId"),
            tags: obj.strings("tags"),
            startTime: obj.double("startTime"),
            extra: obj.extras(excluding: knownKeys)
        )
    }

    /// Stripped form: `name` is derived from `id`, `instrumentation` is inherited from the piece,
    /// `tags` defaults to [] (TRAJ-1), `vibObj` is written only for id 13 (PROP-6b).
    public func toJSON() -> JSONValue {
        var arts: [String: JSONValue] = [:]
        for (k, a) in articulations { arts[k] = a.toJSON() }
        return jsonObject([
            ("id", .number(Double(id))),
            ("pitches", .array(pitches.map { $0.toJSON() })),
            ("durTot", .number(durTot)),
            ("durArray", durArray.map { JSONValue.numbers($0) }),
            ("slope", .number(slope)),
            ("articulations", .object(arts)),
            ("startTime", .optional(startTime)),
            ("num", .optional(num)),
            ("fundID12", .optional(fundID12)),
            // PROP-6b: only meaningful on a vibrato; loaders accept one on any id and ignore it.
            ("vibObj", id == 13 ? vibObj.toJSON() : nil),
            ("vowel", .optional(vowel)),
            ("startConsonant", .optional(startConsonant)),
            ("startConsonantHindi", .optional(startConsonantHindi)),
            ("startConsonantIpa", .optional(startConsonantIpa)),
            ("startConsonantEngTrans", .optional(startConsonantEngTrans)),
            ("endConsonant", .optional(endConsonant)),
            ("endConsonantHindi", .optional(endConsonantHindi)),
            ("endConsonantIpa", .optional(endConsonantIpa)),
            ("endConsonantEngTrans", .optional(endConsonantEngTrans)),
            ("groupId", .optional(groupId)),
            ("automation", automation?.toJSON()),
            ("uniqueId", .string(uniqueId)),
        ], extra: extra)
    }
}
