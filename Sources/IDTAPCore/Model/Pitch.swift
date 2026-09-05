// Pitch — a scale degree in a raga, and the frequency that falls out of it.
//
// Ported from `src/ts/model/pitch.ts`. The whole point of the contract is here: `frequency` is
// derived from (swara, raised, oct, logOffset) AND the raga context (ratios, fundamental), and
// that context is NOT in the pitch JSON any more — it is threaded down from the piece's raga at
// load time. Threaded context wins; embedded (legacy) values are the fallback.

import Foundation

/// One entry of `stratifiedRatios`: sa and pa carry a single ratio, every other swara carries
/// [lowered, raised].
public enum RatioEntry: Equatable, Sendable {
    case scalar(Double)
    case pair([Double])

    public var scalarValue: Double? {
        if case .scalar(let d) = self { return d }
        return nil
    }

    public subscript(index: Int) -> Double? {
        switch self {
        case .scalar(let d): return index == 0 ? d : nil
        case .pair(let a): return index < a.count ? a[index] : nil
        }
    }

    public var json: JSONValue {
        switch self {
        case .scalar(let d): return .number(d)
        case .pair(let a): return .numbers(a)
        }
    }

    /// Every ratio in reading order — what the conformance fixtures flatten before comparing.
    public var flattened: [Double] {
        switch self {
        case .scalar(let d): return [d]
        case .pair(let a): return a
        }
    }

    public static func from(_ value: JSONValue) -> RatioEntry {
        if let a = value.arrayValue { return .pair(a.map { $0.doubleValue ?? 0 }) }
        return .scalar(value.doubleValue ?? 0)
    }
}

public typealias Ratios = [RatioEntry]

public enum PitchError: Error, CustomStringConvertible {
    case invalidSwara(String)
    case missingRatio(swara: Int, raised: Bool)

    public var description: String {
        switch self {
        case .invalidSwara(let s): return "invalid swara: \(s)"
        case .missingRatio(let s, let r): return "no ratio for swara \(s) raised=\(r)"
        }
    }
}

public struct Pitch: Equatable, Sendable {
    public static let sargamNames = ["sa", "re", "ga", "ma", "pa", "dha", "ni"]
    public static let defaultFundamental = 261.63

    /// 12-TET, the Pitch constructor's default when nothing is threaded in.
    public static let defaultRatios: Ratios = [
        .scalar(1),
        .pair([pow(2, 1.0 / 12), pow(2, 2.0 / 12)]),
        .pair([pow(2, 3.0 / 12), pow(2, 4.0 / 12)]),
        .pair([pow(2, 5.0 / 12), pow(2, 6.0 / 12)]),
        .scalar(pow(2, 7.0 / 12)),
        .pair([pow(2, 8.0 / 12), pow(2, 9.0 / 12)]),
        .pair([pow(2, 10.0 / 12), pow(2, 11.0 / 12)]),
    ]

    public var swara: Int
    public var raised: Bool
    public var oct: Int
    public var fundamental: Double
    public var ratios: Ratios
    public var logOffset: Double
    /// Keys of the pitch JSON we do not model, kept so `toJSON` can put them back.
    public var extra: [String: JSONValue]

    public init(swara: Int = 0,
                oct: Int = 0,
                raised: Bool = true,
                fundamental: Double = Pitch.defaultFundamental,
                ratios: Ratios = Pitch.defaultRatios,
                logOffset: Double = 0,
                extra: [String: JSONValue] = [:]) {
        self.swara = swara
        self.oct = oct
        // sa and pa have no lowered variant; the TS constructor forces raised regardless of
        // what the JSON says, and the fixtures pin that override.
        self.raised = (swara == 0 || swara == 4) ? true : raised
        self.fundamental = fundamental
        self.ratios = ratios
        self.logOffset = logOffset
        self.extra = extra
    }

    public init(swara: String,
                oct: Int = 0,
                raised: Bool = true,
                fundamental: Double = Pitch.defaultFundamental,
                ratios: Ratios = Pitch.defaultRatios,
                logOffset: Double = 0) throws {
        guard let idx = Pitch.swaraIndex(swara) else { throw PitchError.invalidSwara(swara) }
        self.init(swara: idx, oct: oct, raised: raised, fundamental: fundamental,
                  ratios: ratios, logOffset: logOffset)
    }

    /// Accepts the full name ("sa", "dha") or the single letter ("s", "d"), either case.
    public static func swaraIndex(_ s: String) -> Int? {
        let lower = s.lowercased()
        if lower.count > 1 { return sargamNames.firstIndex(of: lower) }
        guard let first = lower.first else { return nil }
        return sargamNames.firstIndex { $0.first == first }
    }

    // MARK: - Derived

    public var ratio: Double {
        // sa (0) and pa (4) index the entry directly; everything else picks lowered/raised.
        if swara == 0 || swara == 4 {
            return ratios.indices.contains(swara) ? (ratios[swara][0] ?? 1) : 1
        }
        guard ratios.indices.contains(swara) else { return 1 }
        return ratios[swara][raised ? 1 : 0] ?? 1
    }

    public var frequency: Double {
        ratio * fundamental * pow(2, Double(oct)) * pow(2, logOffset)
    }

    public var nonOffsetFrequency: Double {
        ratio * fundamental * pow(2, Double(oct))
    }

    public var logFreq: Double { log2(frequency) }
    public var nonOffsetLogFreq: Double { log2(nonOffsetFrequency) }

    /// Like a MIDI number, but centred on 0 rather than 60.
    public var numberedPitch: Int {
        let r = raised ? 1 : 0
        switch swara {
        case 0: return oct * 12
        case 1: return oct * 12 + 1 + r
        case 2: return oct * 12 + 3 + r
        case 3: return oct * 12 + 5 + r
        case 4: return oct * 12 + 7
        case 5: return oct * 12 + 8 + r
        case 6: return oct * 12 + 10 + r
        default: return oct * 12
        }
    }

    public var chroma: Int {
        var np = numberedPitch
        while np < 0 { np += 12 }
        return np % 12
    }

    public var sargamLetter: String {
        let s = String(Pitch.sargamNames[swara].prefix(1))
        return raised ? s.uppercased() : s
    }

    public var scaleDegree: Int { swara + 1 }

    public var solfegeLetter: String {
        ["Do", "Ra", "Re", "Me", "Mi", "Fa", "Fi", "Sol", "Le", "La", "Te", "Ti"][chroma]
    }

    public var westernPitch: String {
        ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][chroma]
    }

    /// Combining diacritics that mark the octave in the transcription's labels.
    public var octavedSargamLetter: String { sargamLetter + Pitch.octMark(oct) }

    static func octMark(_ oct: Int) -> String {
        switch oct {
        case -3: return "\u{20E8}"
        case -2: return "\u{0324}"
        case -1: return "\u{0323}"
        case 1: return "\u{0307}"
        case 2: return "\u{0308}"
        case 3: return "\u{20DB}"
        default: return ""
        }
    }

    public func sameAs(_ other: Pitch) -> Bool {
        swara == other.swara && oct == other.oct && raised == other.raised
    }

    // MARK: - Chroma ↔ scale degree

    public static func chromaToScaleDegree(_ chroma: Int) -> (degree: Int, raised: Bool) {
        switch chroma {
        case 0: return (0, true)
        case 1: return (1, false)
        case 2: return (1, true)
        case 3: return (2, false)
        case 4: return (2, true)
        case 5: return (3, false)
        case 6: return (3, true)
        case 7: return (4, true)
        case 8: return (5, false)
        case 9: return (5, true)
        case 10: return (6, false)
        case 11: return (6, true)
        default: return (0, true)
        }
    }

    public static func pitchNumberToChroma(_ pitchNumber: Int) -> Int {
        var chroma = pitchNumber % 12
        while chroma < 0 { chroma += 12 }
        return chroma
    }

    public static func fromPitchNumber(_ pitchNumber: Int,
                                       fundamental: Double = Pitch.defaultFundamental) -> Pitch {
        let oct = Int(floor(Double(pitchNumber) / 12))
        let (degree, raised) = chromaToScaleDegree(pitchNumberToChroma(pitchNumber))
        return Pitch(swara: degree, oct: oct, raised: raised, fundamental: fundamental)
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = ["swara", "raised", "oct", "logOffset", "ratios", "fundamental"]

    /// Threaded `ratios`/`fundamental` win; the pitch's own embedded values are the fallback.
    public static func fromJSON(_ obj: JSONValue,
                                ratios: Ratios? = nil,
                                fundamental: Double? = nil) -> Pitch {
        var swaraIdx = 0
        if let n = obj.int("swara") {
            swaraIdx = n
        } else if let s = obj.string("swara"), let idx = swaraIndex(s) {
            swaraIdx = idx
        }
        let embeddedRatios = obj.array("ratios").map { $0.map(RatioEntry.from) }
        return Pitch(
            swara: swaraIdx,
            oct: obj.int("oct") ?? 0,
            raised: obj.bool("raised") ?? true,
            fundamental: fundamental ?? obj.double("fundamental") ?? defaultFundamental,
            ratios: ratios ?? embeddedRatios ?? defaultRatios,
            logOffset: obj.double("logOffset") ?? 0,
            extra: obj.extras(excluding: knownKeys)
        )
    }

    /// Stripped form (PR #887): ratios and fundamental are inherited, never serialized.
    public func toJSON() -> JSONValue {
        jsonObject([
            ("swara", .number(Double(swara))),
            ("raised", .bool(raised)),
            ("oct", .number(Double(oct))),
            ("logOffset", .number(logOffset)),
        ], extra: extra)
    }
}
