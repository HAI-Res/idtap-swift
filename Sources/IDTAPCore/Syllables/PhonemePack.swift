// Phoneme packs (contract PROP-9): phoneme inventories as data, not code.
//
// `Packs/*.json` are the contract's `packs/*.json`, copied verbatim and bundled as resources
// (a conformance test asserts they are byte-identical to the contract's). Nothing here copies
// a pack's tables into code: every lookup reads the pack JSON.

import Foundation

public struct PhonemePack: Sendable, Equatable {

    /// The pack the legacy per-trajectory fields were written in, and the only one that
    /// projects into them (PROP-8 "Projection").
    public static let legacyPackID = "hindi-urdu"

    /// The pack, exactly as bundled.
    public let json: JSONValue

    public var id: String { json["id"]?.stringValue ?? "" }

    public init(json: JSONValue) { self.json = json }

    // MARK: Tables

    public var consonants: [String: JSONValue] { json["consonants"]?.objectValue ?? [:] }
    public var vowels: [String: JSONValue] { json["vowels"]?.objectValue ?? [:] }
    /// `codas` is either the string `"consonants"` (codas are the consonant table) or a map.
    public var codas: [String: JSONValue] {
        if json["codas"]?.stringValue == "consonants" { return consonants }
        return json["codas"]?.objectValue ?? [:]
    }
    /// The vowel-realization table where the nucleus depends on the coda (Jyutping), or nil.
    public var finals: [String: JSONValue]? {
        guard let f = json["finals"], !f.isNull else { return nil }
        return f.objectValue ?? [:]
    }
    public var tones: [String: JSONValue] { json["tones"]?.objectValue ?? [:] }

    public func flag(_ name: String) -> Bool { json["flags"]?[name]?.boolValue ?? false }

    /// The pack's version (`packVersion`, e.g. hindi-urdu "1.1.0").
    public var packVersion: String? { json["packVersion"]?.stringValue }

    // Keys are NFC in the packs (0.3.1). Swift's String equality and hashing already compare by
    // canonical equivalence, so a stored key in another normalization form (a decomposed ḵ)
    // still finds its entry, and the stored string itself is written back as it came.

    public enum Table: Sendable { case consonants, vowels, codas, tones }

    public func table(_ t: Table) -> [String: JSONValue] {
        switch t {
        case .consonants: return consonants
        case .vowels: return vowels
        case .codas: return codas
        case .tones: return tones
        }
    }

    /// The display-only "sounds like" hint for `key` in `table` (0.3.1), if the pack has one.
    /// Nothing in the projection, the invariants or the guard reads it.
    public func hint(_ table: Table, _ key: String) -> PhonemeHint? {
        self.table(table)[key]?["hint"].flatMap(PhonemeHint.init(json:))
    }

    // MARK: Bundled packs

    /// Every bundled pack by id, loaded once.
    public static let bundled: [String: PhonemePack] = {
        var out: [String: PhonemePack] = [:]
        guard let dir = Bundle.module.url(forResource: "Packs", withExtension: nil),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return out }
        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let json = try? JSONValue.parse(data) else { continue }
            let pack = PhonemePack(json: json)
            out[pack.id] = pack
        }
        return out
    }()

    /// The bundled pack for `id`, or nil when this build does not know it.
    public static func named(_ id: String) -> PhonemePack? { bundled[id] }

    /// The raw bytes of a bundled pack (for the drift check against the contract).
    public static func bundledData(_ id: String) -> Data? {
        guard let url = Bundle.module.url(forResource: id, withExtension: "json", subdirectory: "Packs") else { return nil }
        return try? Data(contentsOf: url)
    }
}

// MARK: - Derived forms (never stored)

public extension PhonemePack {

    /// Key into `finals` (nucleus + coda), or nil when the coda is a cluster.
    static func finalKey(_ syl: Syllable) -> String? {
        if case .cluster = syl.coda { return nil }
        return (syl.nucleus ?? "") + (syl.coda?.single ?? "")
    }

    /// conformance `derive_ipa`: onset IPA + the final's realization where the pack has
    /// `finals`, else nucleus + coda IPA. nil when any part is not in the pack (reporting that
    /// is the invariant check's job).
    func deriveIPA(_ syl: Syllable) -> String? {
        var parts: [String] = []
        for k in syl.onset?.keys ?? [] {
            guard let e = consonants[k] else { return nil }
            parts.append(e["ipa"]?.stringValue ?? "")
        }
        if let finals {
            guard let fk = Self.finalKey(syl), let f = finals[fk] else { return nil }
            parts.append(f["ipa"]?.stringValue ?? "")
        } else {
            if let n = syl.nucleus {
                guard let e = vowels[n] else { return nil }
                parts.append(e["ipa"]?.stringValue ?? "")
            }
            for k in syl.coda?.keys ?? [] {
                guard let e = codas[k] else { return nil }
                parts.append(e["ipa"]?.stringValue ?? "")
            }
        }
        return parts.joined()
    }

    /// conformance `derived_tone`: the tone in one of the pack's `toneSystems` (Jyutping
    /// "nine"): the stored tone, mapped when the syllable is checked (coda p, t or k).
    func derivedTone(_ syl: Syllable, system: String = "nine") -> String? {
        guard let tone = syl.tone else { return nil }
        guard let ts = json["toneSystems"]?[system], !ts.isNull else { return tone }
        let checkedCodas = (ts["checkedCodas"]?.arrayValue ?? []).compactMap(\.stringValue)
        if case .single(let c)? = syl.coda, checkedCodas.contains(c) {
            return ts["checked"]?[tone]?.stringValue ?? tone
        }
        return tone
    }

    /// The four legacy spellings `(iso, hindi, ipa, engTrans)` the projection writes for `key`,
    /// or nil when the legacy fields cannot carry it (conformance `_legacy_entry`).
    func legacyEntry(_ table: Table, _ key: String?) -> (iso: String, hindi: String?, ipa: String?, engTrans: String?)? {
        guard let key else { return nil }
        // Every pack but hindi-urdu projects nothing (Jon, 2026-11-12).
        guard id == Self.legacyPackID else { return nil }
        guard let e = self.table(table)[key] else {
            // An unknown stored string: today's code keeps it and its copies are undefined.
            return (key, nil, nil, nil)
        }
        guard let leg = e["legacy"], let iso = leg["iso"]?.stringValue else {
            return nil  // e.g. the new retroflex ṇa: no legacy form
        }
        return (iso, leg["hindi"]?.stringValue, leg["ipa"]?.stringValue, leg["engTrans"]?.stringValue)
    }
}

/// PROP-9 (contract 0.3.1): a display-only "sounds like" hint for someone who does not know the
/// language. `status` is `proposed` until a speaker reviews it, so UI must not present it as
/// settled. There is no UI for it yet: it is decoded, and the pack keeps it verbatim.
public struct PhonemeHint: Equatable, Sendable {
    public var status: String
    public var en: String
    /// e.g. {"text": "詩", "romanization": "si1"} (values are strings or integers)
    public var example: [String: JSONValue]?
    /// The example on a checked syllable (Jyutping tones), e.g. {"nineTone": 7}.
    public var checkedExample: [String: JSONValue]?
    public var json: JSONValue

    public var isReviewed: Bool { status == "reviewed" }

    public init?(json: JSONValue) {
        guard let status = json["status"]?.stringValue, let en = json["en"]?.stringValue else { return nil }
        self.status = status
        self.en = en
        self.example = json["example"]?.objectValue
        self.checkedExample = json["checkedExample"]?.objectValue
        self.json = json
    }
}
