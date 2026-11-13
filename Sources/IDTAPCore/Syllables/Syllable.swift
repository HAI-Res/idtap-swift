// The syllable tier (contract PROP-8) and the transcription system (PROP-7).
//
// A Syllable is stored as the JSON object it arrived as, and the typed properties read and
// write that object. So a syllable round-trips exactly, whatever it carries: keys this build
// does not know, a value of an unexpected type, a `t` that was never written, a null.
// Swift is the last client in the rollout and its first save to production, so when it
// meets data it does not understand, it keeps that data unchanged.

import Foundation

/// A pack key, or an array of keys where the pack allows clusters (Kurmanji `xw`).
public enum PhonemeKeys: Equatable, Sendable {
    case single(String)
    case cluster([String])

    public var keys: [String] {
        switch self {
        case .single(let k): return [k]
        case .cluster(let ks): return ks
        }
    }

    public var single: String? { if case .single(let k) = self { return k }; return nil }

    /// conformance `_cluster_head`: an onset cluster projects its first key, a coda its last.
    func head(onset: Bool) -> String? {
        switch self {
        case .single(let k): return k
        case .cluster(let ks): return onset ? ks.first : ks.last
        }
    }

    static func from(_ v: JSONValue?) -> PhonemeKeys? {
        guard let v else { return nil }
        if let s = v.stringValue { return .single(s) }
        if let a = v.arrayValue {
            let ks = a.compactMap(\.stringValue)
            return ks.count == a.count ? .cluster(ks) : nil
        }
        return nil
    }

    var json: JSONValue {
        switch self {
        case .single(let k): return .string(k)
        case .cluster(let ks): return .strings(ks)
        }
    }
}

public struct Syllable: Equatable, Sendable {

    /// The syllable's JSON object, the source of truth for every property below.
    public var json: [String: JSONValue]

    public init(json: [String: JSONValue]) { self.json = json }

    /// A syllable starting on trajectory `traj`, with `t` written as 0 (canonical output).
    public init(anchor traj: String, onset: String? = nil, nucleus: String? = nil, coda: String? = nil,
                lyricVowel: String?, source: String) {
        var o: [String: JSONValue] = ["anchor": .object(["traj": .string(traj), "t": .number(0)])]
        if let onset { o["onset"] = .string(onset) }
        if let nucleus { o["nucleus"] = .string(nucleus) }
        if let coda { o["coda"] = .string(coda) }
        o["lyric"] = .object(["vowel": lyricVowel.map(JSONValue.string) ?? .null, "source": .string(source)])
        self.json = o
    }

    public func toJSON() -> JSONValue { .object(json) }

    // MARK: Anchor

    /// uniqueId of the trajectory the syllable starts on ("" when malformed).
    public var anchorTraj: String {
        get { json["anchor"]?["traj"]?.stringValue ?? "" }
        set { setAnchor("traj", .string(newValue)) }
    }

    /// Position inside the anchor trajectory; absent reads as 0. Must be 0 in 0.3.x.
    public var anchorT: Double { json["anchor"]?["t"]?.doubleValue ?? 0 }

    private mutating func setAnchor(_ key: String, _ value: JSONValue) {
        var a = json["anchor"]?.objectValue ?? [:]
        a[key] = value
        json["anchor"] = .object(a)
    }

    // MARK: Fields

    public var orthography: String? { json["orthography"]?.stringValue }
    public var romanization: String? { json["romanization"]?.stringValue }
    public var tone: String? { json["tone"]?.stringValue }
    public var wordStart: Bool? { json["wordStart"]?.boolValue }

    public var onset: PhonemeKeys? {
        get { PhonemeKeys.from(json["onset"]) }
        set { json["onset"] = newValue?.json }
    }

    public var nucleus: String? {
        get { json["nucleus"]?.stringValue }
        set { json["nucleus"] = newValue.map(JSONValue.string) }
    }

    public var coda: PhonemeKeys? {
        get { PhonemeKeys.from(json["coda"]) }
        set { json["coda"] = newValue?.json }
    }

    /// `lyric.vowel`: the vowel the text says (null when the syllable has none).
    public var lyricVowel: String? { json["lyric"]?["vowel"]?.stringValue }
    public var lyricSource: String? { json["lyric"]?["source"]?.stringValue }
    public var sungVowel: String? { json["sung"]?["vowel"]?.stringValue }

    /// Sets `nucleus` and `lyric.vowel` together, as editors must (PROP-8
    /// `nucleus-lyric-mismatch`), with the provenance of the change.
    public mutating func setVowel(_ vowel: String?, source: String) {
        nucleus = vowel
        var lyric = json["lyric"]?.objectValue ?? [:]
        lyric["vowel"] = vowel.map(JSONValue.string) ?? .null
        lyric["source"] = .string(source)
        json["lyric"] = .object(lyric)
    }

    /// The parts the legacy fields can express (conformance `_comparable`): anchor, onset,
    /// nucleus, coda and lyric.vowel; lyric.source is not compared.
    var comparable: JSONValue {
        var c: [String: JSONValue] = ["traj": .string(anchorTraj), "t": .number(anchorT)]
        for f in ["onset", "nucleus", "coda"] {
            if let v = json[f], !v.isNull { c[f] = v }
        }
        c["vowel"] = lyricVowel.map(JSONValue.string) ?? .null
        return .object(c)
    }
}

/// PROP-7: the transcription system a piece is written in. Kept as the object it arrived as,
/// so unknown ids and unknown components go back out unchanged.
public struct TranscriptionSystem: Equatable, Sendable {

    /// The Hindustani defaults an absent `system` (or an absent component) stands for.
    public static let hindustani: [String: JSONValue] = [
        "pitch": .string("raga"), "phonology": .string("hindi-urdu"),
        "rhythm": .string("tala"), "display": .strings(["sargam", "Deva"]),
    ]

    /// The stored `system` value, verbatim (normally an object).
    public var json: JSONValue

    public init(json: JSONValue) { self.json = json }

    /// conformance `resolve_system`: the defaults, overlaid with every stored component.
    public static func resolve(_ system: TranscriptionSystem?) -> [String: JSONValue] {
        var out = hindustani
        for (k, v) in system?.json.objectValue ?? [:] { out[k] = v }
        return out
    }

    public static func phonology(_ system: TranscriptionSystem?) -> String {
        resolve(system)["phonology"]?.stringValue ?? PhonemePack.legacyPackID
    }
}
