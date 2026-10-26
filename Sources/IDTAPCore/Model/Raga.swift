// Raga — the tuning context every Pitch in a piece is interpreted against.
//
// Ported from `src/ts/model/raga.ts`. Two things matter more than the rest:
//   • `stratifiedRatios` is what gets threaded into every Pitch, and it has a guard for the case
//     where the stored `ratios` and the (later-edited, DB-fetched) `ruleSet` disagree in count.
//   • `getFrequencies` derives from `getPitches`, not from `ratios`, so anything zipping
//     positions with pitch-derived labels by index stays 1:1 (idtap#25).

import Foundation

/// Presence of a swara in the raga. sa and pa are single booleans; the rest carry both variants.
public enum SwaraRule: Equatable, Sendable {
    case single(Bool)
    case variants(lowered: Bool, raised: Bool)

    public var lowered: Bool {
        switch self {
        case .single: return false
        case .variants(let l, _): return l
        }
    }

    public var raised: Bool {
        switch self {
        case .single(let b): return b
        case .variants(_, let r): return r
        }
    }

    public var count: Int {
        switch self {
        case .single(let b): return b ? 1 : 0
        case .variants(let l, let r): return (l ? 1 : 0) + (r ? 1 : 0)
        }
    }

    public var json: JSONValue {
        switch self {
        case .single(let b): return .bool(b)
        case .variants(let l, let r): return .object(["lowered": .bool(l), "raised": .bool(r)])
        }
    }

    public static func from(_ v: JSONValue) -> SwaraRule {
        if let o = v.objectValue {
            return .variants(lowered: o["lowered"]?.boolValue ?? false,
                             raised: o["raised"]?.boolValue ?? false)
        }
        return .single(v.boolValue ?? false)
    }
}

/// Ratio per swara variant. Same shape as a rule set, values instead of flags.
public enum TuningEntry: Equatable, Sendable {
    case single(Double)
    case variants(lowered: Double, raised: Double)

    public var singleValue: Double {
        switch self {
        case .single(let d): return d
        case .variants(_, let r): return r
        }
    }

    public var lowered: Double {
        switch self {
        case .single(let d): return d
        case .variants(let l, _): return l
        }
    }

    public var raised: Double {
        switch self {
        case .single(let d): return d
        case .variants(_, let r): return r
        }
    }

    public var json: JSONValue {
        switch self {
        case .single(let d): return .number(d)
        case .variants(let l, let r): return .object(["lowered": .number(l), "raised": .number(r)])
        }
    }

    public static func from(_ v: JSONValue) -> TuningEntry {
        if let o = v.objectValue {
            return .variants(lowered: o["lowered"]?.doubleValue ?? 1,
                             raised: o["raised"]?.doubleValue ?? 1)
        }
        return .single(v.doubleValue ?? 1)
    }
}

public struct Raga: Equatable, Sendable {
    public static let sargam = Pitch.sargamNames

    /// The constructor's default rule set: Yaman.
    public static let yamanRuleSet: [SwaraRule] = [
        .single(true),
        .variants(lowered: false, raised: true),
        .variants(lowered: false, raised: true),
        .variants(lowered: false, raised: true),
        .single(true),
        .variants(lowered: false, raised: true),
        .variants(lowered: false, raised: true),
    ]

    /// 12-TET, the fallback tuning. NOTE: the TS module mutates its single shared `etTuning`
    /// object whenever a Raga is built without a `tuning` — a global that leaks one raga's
    /// ratios into the next. Value semantics here mean each Raga gets its own copy, which is
    /// the intended behaviour; see HANDOFF.md.
    public static let etTuning: [TuningEntry] = [
        .single(1),
        .variants(lowered: pow(2, 1.0 / 12), raised: pow(2, 2.0 / 12)),
        .variants(lowered: pow(2, 3.0 / 12), raised: pow(2, 4.0 / 12)),
        .variants(lowered: pow(2, 5.0 / 12), raised: pow(2, 6.0 / 12)),
        .single(pow(2, 7.0 / 12)),
        .variants(lowered: pow(2, 8.0 / 12), raised: pow(2, 9.0 / 12)),
        .variants(lowered: pow(2, 10.0 / 12), raised: pow(2, 11.0 / 12)),
    ]

    public var name: String
    public var fundamental: Double
    public var ruleSet: [SwaraRule]
    public var tuning: [TuningEntry]
    /// Flat, one entry per pitch present in the rule set, in rule-set order.
    public var ratios: [Double]
    public var extra: [String: JSONValue]

    public init(name: String = "Yaman",
                fundamental: Double = Pitch.defaultFundamental,
                ruleSet: [SwaraRule] = Raga.yamanRuleSet,
                ratios: [Double]? = nil,
                tuning: [TuningEntry]? = nil,
                extra: [String: JSONValue] = [:]) {
        self.name = name
        self.ruleSet = ruleSet
        self.fundamental = fundamental
        self.tuning = tuning ?? Raga.etTuning
        self.extra = extra
        // PROP-1/RAGA-2: preserve provided (transcription) ratios; only generate when absent.
        self.ratios = ratios ?? Raga.generateRatios(ruleSet: ruleSet)

        // Sync tuning from ratios, but only when the counts line up — otherwise the positional
        // walk would index past the mapping.
        if self.ratios.count == ruleSetNumPitches {
            for (rIdx, ratio) in self.ratios.enumerated() {
                guard let (swara, variant) = ratioIdxToTuningTuple(rIdx) else { continue }
                switch variant {
                case .none:
                    self.tuning[swara] = .single(ratio)
                case .lowered:
                    self.tuning[swara] = .variants(lowered: ratio, raised: self.tuning[swara].raised)
                case .raised:
                    self.tuning[swara] = .variants(lowered: self.tuning[swara].lowered, raised: ratio)
                }
            }
        }
    }

    // MARK: - Rule set queries

    public var ruleSetNumPitches: Int { ruleSet.reduce(0) { $0 + $1.count } }

    enum Variant { case none, lowered, raised }

    /// Which (swara, variant) the flat `ratios[idx]` refers to.
    func ratioIdxToTuningTuple(_ idx: Int) -> (Int, Variant)? {
        var mapping: [(Int, Variant)] = []
        for (sIdx, rule) in ruleSet.enumerated() {
            switch rule {
            case .single(let present):
                if present { mapping.append((sIdx, .none)) }
            case .variants(let l, let r):
                if l { mapping.append((sIdx, .lowered)) }
                if r { mapping.append((sIdx, .raised)) }
            }
        }
        return mapping.indices.contains(idx) ? mapping[idx] : nil
    }

    static func generateRatios(ruleSet: [SwaraRule]) -> [Double] {
        var out: [Double] = []
        for (sIdx, rule) in ruleSet.enumerated() {
            let et = etTuning[sIdx]
            switch rule {
            case .single(let present):
                if present, case .single(let v) = et { out.append(v) }
            case .variants(let l, let r):
                if l { out.append(et.lowered) }
                if r { out.append(et.raised) }
            }
        }
        return out
    }

    public var sargamLetters: [String] {
        var out: [String] = []
        for (sIdx, rule) in ruleSet.enumerated() {
            let letter = String(Raga.sargam[sIdx].prefix(1))
            switch rule {
            case .single(let present):
                if present { out.append(letter.uppercased()) }
            case .variants(let l, let r):
                if l { out.append(letter) }
                if r { out.append(letter.uppercased()) }
            }
        }
        return out
    }

    public var sargamNames: [String] {
        var out: [String] = []
        for (sIdx, rule) in ruleSet.enumerated() {
            let n = Raga.sargam[sIdx]
            switch rule {
            case .single(let present):
                if present { out.append(n.prefix(1).uppercased() + n.dropFirst()) }
            case .variants(let l, let r):
                if l { out.append(n) }
                if r { out.append(n.prefix(1).uppercased() + n.dropFirst()) }
            }
        }
        return out
    }

    public func pitchNumberToSargamLetter(_ pitchNumber: Int) -> String? {
        let (degree, raised) = Pitch.chromaToScaleDegree(Pitch.pitchNumberToChroma(pitchNumber))
        let letter = String(Raga.sargam[degree].prefix(1))
        switch ruleSet[degree] {
        case .single(let present):
            return present ? letter.uppercased() : nil
        case .variants(let l, let r):
            if raised { return r ? letter.uppercased() : nil }
            return l ? letter : nil
        }
    }

    /// Every pitch number in [low, high] that the raga admits, inclusive.
    public func getPitchNumbers(_ low: Int, _ high: Int) -> [Int] {
        guard low <= high else { return [] }
        return (low...high).filter { pitchNumberToSargamLetter($0) != nil }
    }

    public func pitchNumberToScaleNumber(_ pitchNumber: Int) -> Int? {
        let oct = Int(floor(Double(pitchNumber) / 12))
        let chroma = Pitch.pitchNumberToChroma(pitchNumber)
        let mainOct = getPitchNumbers(0, 11)
        guard let idx = mainOct.firstIndex(of: chroma) else { return nil }
        return idx + oct * mainOct.count
    }

    public func scaleNumberToPitchNumber(_ scaleNumber: Int) -> Int? {
        let mainOct = getPitchNumbers(0, 11)
        guard !mainOct.isEmpty else { return nil }
        let oct = Int(floor(Double(scaleNumber) / Double(mainOct.count)))
        var n = scaleNumber
        while n < 0 { n += mainOct.count }
        return mainOct[n % mainOct.count] + oct * 12
    }

    // MARK: - Ratios

    /// The (number | number[])[] shape a Pitch indexes by swara. When the stored `ratios` and the
    /// rule set disagree in count — old transcription, rule set later gained a variant — fall
    /// back to `tuning`, which holds a value for every variant and was synced from these same
    /// ratios at save time, so existing pitches keep their exact frequencies.
    public var stratifiedRatios: Ratios {
        let aligned = ratios.count == ruleSetNumPitches
        var out: Ratios = []
        var ct = 0
        for (sIdx, rule) in ruleSet.enumerated() {
            let t = tuning[sIdx]
            switch rule {
            case .single(let present):
                if present {
                    out.append(.scalar(aligned ? ratios[ct] : t.singleValue))
                    ct += 1
                } else {
                    out.append(.scalar(t.singleValue))
                }
            case .variants(let l, let r):
                var pair: [Double] = []
                if l {
                    pair.append(aligned ? ratios[ct] : t.lowered)
                    ct += 1
                } else {
                    pair.append(t.lowered)
                }
                if r {
                    pair.append(aligned ? ratios[ct] : t.raised)
                    ct += 1
                } else {
                    pair.append(t.raised)
                }
                out.append(.pair(pair))
            }
        }
        return out
    }

    // MARK: - Pitches

    public func getPitches(low: Double = 100, high: Double = 800) -> [Pitch] {
        let ratios = stratifiedRatios
        var pitches: [Pitch] = []

        func add(swara: Int, raised: Bool, ratio: Double) {
            let freq = ratio * fundamental
            guard freq > 0 else { return }
            let octsBelow = Int(ceil(log2(low / freq)))
            let octsAbove = Int(floor(log2(high / freq)))
            guard octsBelow <= octsAbove else { return }
            for i in octsBelow...octsAbove {
                pitches.append(Pitch(swara: swara, oct: i, raised: raised,
                                     fundamental: fundamental, ratios: ratios))
            }
        }

        for (sIdx, rule) in ruleSet.enumerated() {
            let t = tuning[sIdx]
            switch rule {
            case .single(let present):
                if present { add(swara: sIdx, raised: true, ratio: t.singleValue) }
            case .variants(let l, let r):
                if l { add(swara: sIdx, raised: false, ratio: t.lowered) }
                if r { add(swara: sIdx, raised: true, ratio: t.raised) }
            }
        }
        pitches.sort { $0.frequency < $1.frequency }
        return pitches.filter { $0.frequency >= low && $0.frequency <= high }
    }

    /// Derived from `getPitches` on purpose (idtap#25) so labels and positions stay 1:1.
    public func getFrequencies(low: Double = 100, high: Double = 800) -> [Double] {
        getPitches(low: low, high: high).map(\.frequency)
    }

    /// Quantises to the nearest raga pitch and takes swara/oct/raised from that pitch itself
    /// (idtap#26) — indexing into `ratios` breaks whenever the stored ratios and the rule set
    /// disagree.
    public func pitchFromLogFreq(_ logFreq: Double) -> Pitch {
        let pitches = getPitches(low: 75, high: 2400)
        guard !pitches.isEmpty else {
            return Pitch(fundamental: fundamental, ratios: stratifiedRatios, logOffset: 0)
        }
        let options = pitches.map { log2($0.frequency) }
        // `getClosest` reduces without a seed and only replaces on a strictly smaller distance,
        // so ties keep the earlier (lower) option.
        var bestIdx = 0
        for i in 1..<options.count where abs(options[i] - logFreq) < abs(options[bestIdx] - logFreq) {
            bestIdx = i
        }
        let chosen = pitches[bestIdx]
        return Pitch(swara: chosen.swara,
                     oct: chosen.oct,
                     raised: chosen.raised,
                     fundamental: fundamental,
                     ratios: stratifiedRatios,
                     logOffset: logFreq - options[bestIdx])
    }

    /// The four sitar drone strings: Sa (oct 2), Sa (oct 1), Pa (oct 1) when the raga has pa,
    /// and Ga (oct 1) only when exactly one ga variant is present. nil means a silent string.
    public var chikariPitches: [Pitch?] {
        let ratios = stratifiedRatios
        var pa: Pitch? = nil
        if ruleSet[4].raised {
            pa = Pitch(swara: 4, oct: 1, fundamental: fundamental, ratios: ratios)
        }
        var ga: Pitch? = nil
        if case .variants(let l, let r) = ruleSet[2] {
            if l && !r {
                ga = Pitch(swara: 2, oct: 1, raised: false, fundamental: fundamental, ratios: ratios)
            } else if r && !l {
                ga = Pitch(swara: 2, oct: 1, raised: true, fundamental: fundamental, ratios: ratios)
            }
        }
        return [
            Pitch(swara: 0, oct: 2, fundamental: fundamental, ratios: ratios),
            Pitch(swara: 0, oct: 1, fundamental: fundamental, ratios: ratios),
            pa,
            ga,
        ]
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = ["name", "fundamental", "ratios", "tuning", "ruleSet"]

    public static func fromJSON(_ obj: JSONValue) -> Raga {
        let rules: [SwaraRule]? = obj.object("ruleSet").map { o in
            sargam.map { SwaraRule.from(o[$0] ?? .bool(false)) }
        }
        let tuning: [TuningEntry]? = obj.object("tuning").map { o in
            sargam.enumerated().map { idx, key in
                o[key].map(TuningEntry.from) ?? Raga.etTuning[idx]
            }
        }
        return Raga(name: obj.string("name") ?? "Yaman",
                    fundamental: obj.double("fundamental") ?? Pitch.defaultFundamental,
                    ruleSet: rules ?? yamanRuleSet,
                    ratios: obj.doubles("ratios"),
                    tuning: tuning,
                    extra: obj.extras(excluding: knownKeys))
    }

    public func toJSON() -> JSONValue {
        var ruleSetObj: [String: JSONValue] = [:]
        var tuningObj: [String: JSONValue] = [:]
        for (i, key) in Raga.sargam.enumerated() {
            ruleSetObj[key] = ruleSet[i].json
            tuningObj[key] = tuning[i].json
        }
        return jsonObject([
            ("name", .string(name)),
            ("fundamental", .number(fundamental)),
            ("ratios", .numbers(ratios)),
            ("tuning", .object(tuningObj)),
            // PROP-1: the ruleSet is serialized so the raga is self-contained.
            ("ruleSet", .object(ruleSetObj)),
        ], extra: extra)
    }

    /// Rule-set grafting, as `EditorComponent.vue` does before `Piece.fromJSON`: the raga's
    /// current rules are fetched from `/getRaagRule` by name and injected into the raw JSON.
    /// Accepts either the endpoint's `{rules: …}` envelope or a bare rule-set object.
    /// True when the serialized raga carries a usable rule set (ruleSetHeal.ts `hasStoredRuleSet`).
    public static func hasStoredRuleSet(_ ragaJSON: JSONValue) -> Bool {
        guard let rs = ragaJSON["ruleSet"]?.objectValue else { return false }
        return !rs.isEmpty
    }

    public static func graftRuleSet(into ragaJSON: JSONValue, rules: JSONValue) -> JSONValue {
        let ruleSet = rules["rules"] ?? rules
        guard ruleSet.objectValue != nil, var obj = ragaJSON.objectValue else { return ragaJSON }
        obj["ruleSet"] = ruleSet
        return .object(obj)
    }
}
