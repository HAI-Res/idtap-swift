// The syllable tier's rules (contract PROP-8): heal, projection, invariants, the write guard
// and re-homing. Each function ports the function of the same name in the contract's
// `conformance/syllables.py`, which is normative; the comments name it.
//
// Terms (as there): a track is `phraseGrid[k]`; "row 0" is `trajectoryGrid[0]`, the melodic
// row and the only one syllables live on; a silence is a trajectory with id 12.
//
// Persisted vs effective. `Phrase.syllables` is what the document stores (nil = the key is
// absent: not healed yet). The *effective* syllables add the in-memory heal of every phrase
// without the key. The feature flag is `piece.system` being present ("tier enabled"):
// with it, the loader persists the heal; without it, the tier is preserved and never
// created (PROP-8 "Tier disabled"). A phrase "carries the tier" when its syllables are
// persisted; those phrases' legacy fields are the projection of the tier, in memory as well
// as on the wire.

import Foundation

/// The nine legacy wire fields of one trajectory plus its 'consonant' articulations at
/// "0.00" (`art0`) and "1.00" (`art1`), in the shape the contract fixtures use.
public struct LegacyFields: Equatable, Sendable {
    public var fields: [String: String] = [:]
    public var art0: Articulation?
    public var art1: Articulation?

    public static let wireFields = [
        "vowel",
        "startConsonant", "startConsonantHindi", "startConsonantIpa", "startConsonantEngTrans",
        "endConsonant", "endConsonantHindi", "endConsonantIpa", "endConsonantEngTrans",
    ]

    public init() {}

    /// conformance `legacy_of_traj`: the fields as a trajectory holds them.
    public init(of t: Trajectory) {
        let values: [String?] = [t.vowel, t.startConsonant, t.startConsonantHindi, t.startConsonantIpa,
                                 t.startConsonantEngTrans, t.endConsonant, t.endConsonantHindi,
                                 t.endConsonantIpa, t.endConsonantEngTrans]
        for (k, v) in zip(Self.wireFields, values) where v != nil { fields[k] = v }
        if let a = t.articulations["0.00"], a.name == "consonant" { art0 = a }
        if let a = t.articulations["1.00"], a.name == "consonant" { art1 = a }
    }

    /// `{field: value, "art0": {…} | null, "art1": {…} | null}` as in `expected.legacy`.
    public func toJSON() -> JSONValue {
        var o = fields.mapValues(JSONValue.string)
        o["art0"] = art0?.toJSON() ?? .null
        o["art1"] = art1?.toJSON() ?? .null
        return .object(o)
    }
}

/// What the loader found in a document's syllable tier, before it changed anything.
public struct SyllableLoadReport: Equatable, Sendable {
    /// Invariant violations at error level: (code, location), sorted.
    public var errors: [SyllableViolation] = []
    /// Warnings (`track-not-vocal`): shown, never refused.
    public var warnings: [SyllableViolation] = []
    /// The write guard on the document as stored.
    public var legacySafe = true
    public var legacySafeReasons: [String] = []

    public init() {}
}

public struct SyllableViolation: Equatable, Sendable, Comparable {
    public var code: String
    public var location: String

    public static func < (a: Self, b: Self) -> Bool { (a.code, a.location) < (b.code, b.location) }
}

public enum SyllableTier {
    /// Instrumentation labels that count as a vocal track, pack-independent.
    public static let vocalInstruments: Set<String> = ["Vocal (M)", "Vocal (F)"]
    /// Codes reported at warn level.
    public static let warningCodes: Set<String> = ["track-not-vocal"]
    /// Syllable fields the legacy projection can carry.
    static let legacyHoldable: Set<String> = ["anchor", "onset", "nucleus", "coda", "lyric"]

    /// Python truthiness of a JSON value (the reference's `any(ph.get("syllables") ...)`).
    static func truthy(_ v: JSONValue) -> Bool {
        switch v {
        case .null: return false
        case .bool(let b): return b
        case .number(let d): return d != 0
        case .string(let s): return !s.isEmpty
        case .array(let a): return !a.isEmpty
        case .object(let o): return !o.isEmpty
        }
    }

    static func hasPhonetics(_ t: Trajectory) -> Bool {
        t.vowel != nil || t.startConsonant != nil || t.endConsonant != nil
    }

    /// `Phrase.firstTrajIdxs` with null == absent (SYL-1): the loader already reads a stored
    /// null as nil, so this is the model's own rule.
    static func firstTrajIdxs(_ trajs: [Trajectory]) -> [Int] {
        var idxs: [Int] = []
        var ct = 0
        var silentTrigger = false
        var lastVowel: String? = nil
        var endTrigger = false
        for (i, t) in trajs.enumerated() {
            if t.id != 12 {
                if ct == 0 || silentTrigger || t.startConsonant != nil || endTrigger || t.vowel != lastVowel {
                    idxs.append(i)
                }
                ct += 1
                endTrigger = t.endConsonant != nil
                lastVowel = t.vowel
            }
            silentTrigger = t.id == 12
        }
        return idxs
    }

    /// conformance `heal_phrase`: one syllable per `firstTrajIdxs` start, spanning to the next
    /// start or a silence. `source` is 'pack' for the heal.
    static func healPhrase(_ trajs: [Trajectory], source: String = "pack") -> [Syllable] {
        let idxs = firstTrajIdxs(trajs)
        var out: [Syllable] = []
        for (n, i) in idxs.enumerated() {
            let stop = n + 1 < idxs.count ? idxs[n + 1] : trajs.count
            var span: [Trajectory] = []
            for t in trajs[i..<stop] {
                if t.id == 12 { break }
                span.append(t)
            }
            guard let first = span.first, let last = span.last else { continue }
            out.append(Syllable(anchor: first.uniqueId, onset: first.startConsonant, nucleus: first.vowel,
                                coda: last.endConsonant, lyricVowel: first.vowel, source: source))
        }
        return out
    }
}

// MARK: - Piece: system, pack, effective syllables

public extension Piece {

    /// The feature flag (PROP-7): the syllable tier is created and edited only when the piece
    /// names its system. Without it the tier is preserved, never created.
    var syllableTierEnabled: Bool { system != nil }

    /// The system after defaults (`resolve_system`).
    var resolvedSystem: [String: JSONValue] { TranscriptionSystem.resolve(system) }

    /// The piece's phoneme pack, or nil when this build does not bundle it.
    var pack: PhonemePack? { PhonemePack.named(TranscriptionSystem.phonology(system)) }

    /// Whether this build may heal or create syllables for the piece: the flag is on and the
    /// pack is one it bundles. For a phonology it does not know, the stored tier is kept
    /// verbatim and nothing is healed or created (PROVISIONAL: contract-syllables, 2026-11-13,
    /// pending Jon's decision; it may become a contract case).
    var canCreateSyllables: Bool { syllableTierEnabled && pack != nil }

    /// Whether the legacy vowel / consonant editors are offered: only on a hindi-urdu piece
    /// (Jon, 2026-11-13). The syllable editor is to be the entry method for every tradition;
    /// on Hindi pieces the legacy editors stay until it ships, then retire.
    var legacyPhonemeEditorsAvailable: Bool {
        TranscriptionSystem.phonology(system) == PhonemePack.legacyPackID
    }

    /// conformance `vocal_track`: syllables live on vocal tracks only (Jon, 2026-11-13). A
    /// track is vocal when its stored instrumentation label is a vocal one; a missing label
    /// is not vocal. On any other track nothing is healed or created, the projection never
    /// runs (its legacy fields stay exactly as stored: the editor's default `a` on an
    /// instrumental trajectory is not text), and a stored tier is kept, warned about
    /// (`track-not-vocal`) and not projected.
    func isVocalTrack(_ k: Int) -> Bool {
        let labels = instrumentationLabels
        return k >= 0 && k < labels.count && SyllableTier.vocalInstruments.contains(labels[k])
    }

    /// Whether any row-0 trajectory of the track has a vowel or a consonant.
    func trackHasPhonetics(_ track: Int) -> Bool {
        phraseGrid[track].contains { $0.trajectoryGrid[0].contains(where: SyllableTier.hasPhonetics) }
    }

    /// conformance `heal_piece`, per track, with nil where the phrase has no `syllables` key
    /// after the heal: each phrase's persisted syllables, else on a vocal track the heal of its
    /// legacy fields (`[]` on a track with no phonetic data), else nil (non-vocal tracks and
    /// unbundled phonologies are never healed, not even for reads).
    func healedSyllables(track: Int) -> [[Syllable]?] {
        let heals = pack != nil && isVocalTrack(track)
        let phonetic = heals && phraseGrid[track].contains { $0.syllables == nil } ? trackHasPhonetics(track) : false
        return phraseGrid[track].map { ph in
            if ph.hasUnreadableSyllables { return nil }
            return ph.syllables ?? (heals ? (phonetic ? SyllableTier.healPhrase(ph.trajectoryGrid[0]) : []) : nil)
        }
    }

    /// `healedSyllables` with an absent key read as no syllables.
    func effectiveSyllables(track: Int) -> [[Syllable]] { healedSyllables(track: track).map { $0 ?? [] } }

    func effectiveSyllableGrid() -> [[[Syllable]]] { phraseGrid.indices.map { effectiveSyllables(track: $0) } }

    /// `syllable_grid(heal_piece(piece))`, nil = no key, including the tracks beyond the
    /// instrumentation that this model keeps verbatim (`unmodelledTracks`).
    func healedSyllableGrid() -> [[[Syllable]?]] {
        phraseGrid.indices.map { healedSyllables(track: $0) } + unmodelledTracks.map { track in
            (track.arrayValue ?? []).map { ph in
                ph["syllables"]?.arrayValue.map { $0.compactMap { $0.objectValue.map(Syllable.init(json:)) } }
            }
        }
    }

    /// Persists the heal of every phrase that has no syllables yet (the flag-on load step).
    mutating func persistHealedSyllables() {
        guard pack != nil else { return }
        for k in phraseGrid.indices where isVocalTrack(k) {
            let eff = effectiveSyllables(track: k)
            for p in phraseGrid[k].indices where phraseGrid[k][p].syllables == nil {
                if let healed = eff[p] as [Syllable]?, !phraseGrid[k][p].hasUnreadableSyllables {
                    phraseGrid[k][p].syllables = healed
                }
            }
        }
    }

    /// Derived IPA of every effective syllable in reading order (`derive_ipa`).
    func derivedIPA() -> [String?] {
        guard let pack else { return [] }
        return effectiveSyllableGrid().flatMap { $0.flatMap { $0.map(pack.deriveIPA) } }
    }
}

// MARK: - Projection (dual-write)

public extension Piece {

    /// A syllable and the row-0 trajectories it spans, as (phrase, traj) indices.
    struct SyllableSpan: Equatable, Sendable {
        public var syllable: Syllable
        public var phraseIdx: Int
        public var trajs: [(p: Int, i: Int)]
        public static func == (a: Self, b: Self) -> Bool {
            a.syllable == b.syllable && a.phraseIdx == b.phraseIdx
                && a.trajs.map(\.p) == b.trajs.map(\.p) && a.trajs.map(\.i) == b.trajs.map(\.i)
        }
    }

    /// conformance `spans`: each syllable runs from its anchor to the next anchor or a silence,
    /// across phrase boundaries. Also returns the non-silent trajectories no syllable covers.
    /// By default the spans of the STORED syllables, as the reference `spans` reads
    /// `phrase.syllables`: a phrase without the key contributes no anchors.
    func syllableSpans(track: Int, syllables eff: [[Syllable]]? = nil) -> (spans: [SyllableSpan], uncovered: [(p: Int, i: Int)]) {
        let eff = eff ?? phraseGrid[track].map { $0.syllables ?? [] }
        var anchors: [String: (Syllable, Int)] = [:]
        for (p, list) in eff.enumerated() {
            for s in list { anchors[s.anchorTraj] = (s, p) }  // a later duplicate wins, as a dict does
        }
        var out: [SyllableSpan] = []
        var uncovered: [(p: Int, i: Int)] = []
        var open = false
        for (p, ph) in phraseGrid[track].enumerated() {
            for (i, t) in ph.trajectoryGrid[0].enumerated() {
                if t.id == 12 { open = false; continue }
                if let (s, sp) = anchors[t.uniqueId] {
                    out.append(SyllableSpan(syllable: s, phraseIdx: sp, trajs: []))
                    open = true
                }
                if open { out[out.count - 1].trajs.append((p, i)) } else { uncovered.append((p, i)) }
            }
        }
        return (out, uncovered)
    }

    /// conformance `project_piece` for one track: the legacy fields of every row-0 trajectory,
    /// keyed by uniqueId.
    func projection(track: Int, syllables eff: [[Syllable]]? = nil) -> [String: LegacyFields] {
        var res: [String: LegacyFields] = [:]
        guard isVocalTrack(track) else {
            // never projected: the stored fields stand
            for ph in phraseGrid[track] { for t in ph.trajectoryGrid[0] { res[t.uniqueId] = LegacyFields(of: t) } }
            return res
        }
        for ph in phraseGrid[track] { for t in ph.trajectoryGrid[0] { res[t.uniqueId] = LegacyFields() } }
        guard let pack else { return res }  // an unknown pack projects nothing, like every non-Hindi one
        let row = phraseGrid[track].map { $0.trajectoryGrid[0] }
        for span in syllableSpans(track: track, syllables: eff).spans {
            let s = span.syllable
            let v = pack.legacyEntry(.vowels, s.lyricVowel)
            let on = pack.legacyEntry(.consonants, s.onset?.head(onset: true))
            let co = pack.legacyEntry(.codas, s.coda?.head(onset: false))
            let uids = span.trajs.map { row[$0.p][$0.i].uniqueId }
            if let v { for u in uids { res[u]?.fields["vowel"] = v.iso } }
            for (c, uid, prefix, isStart) in [(on, uids.first, "startConsonant", true), (co, uids.last, "endConsonant", false)] {
                guard let c, let uid else { continue }
                res[uid]?.fields[prefix] = c.iso
                if let x = c.hindi { res[uid]?.fields[prefix + "Hindi"] = x }
                if let x = c.ipa { res[uid]?.fields[prefix + "Ipa"] = x }
                if let x = c.engTrans { res[uid]?.fields[prefix + "EngTrans"] = x }
                let art = Articulation(name: "consonant", stroke: c.iso, hindi: c.hindi, ipa: c.ipa, engTrans: c.engTrans)
                if isStart { res[uid]?.art0 = art } else { res[uid]?.art1 = art }
            }
        }
        return res
    }

    /// The projection of every track, keyed by uniqueId (`project_piece`).
    func projection() -> [String: LegacyFields] {
        var out: [String: LegacyFields] = [:]
        for k in phraseGrid.indices { out.merge(projection(track: k)) { _, b in b } }
        return out
    }

    /// conformance `apply_projection`, in memory, on the phrases that carry the tier (every
    /// phrase once the flag is on). Phrases without persisted syllables keep their legacy
    /// fields exactly as loaded: that is "still writes the legacy fields as today".
    mutating func applySyllableProjection(track: Int? = nil) {
        for k in track.map({ [$0] }) ?? Array(phraseGrid.indices) where phraseGrid.indices.contains(k) {
            guard isVocalTrack(k), phraseGrid[k].contains(where: { $0.syllables != nil }) else { continue }
            let proj = projection(track: k)
            let pack = self.pack
            for p in phraseGrid[k].indices where phraseGrid[k][p].syllables != nil {
                for i in phraseGrid[k][p].trajectoryGrid[0].indices {
                    let uid = phraseGrid[k][p].trajectoryGrid[0][i].uniqueId
                    phraseGrid[k][p].trajectoryGrid[0][i].applyLegacy(proj[uid] ?? LegacyFields(), pack: pack)
                }
            }
        }
    }
}

extension Trajectory {
    /// Writes projected legacy fields: the nine wire fields, the in-memory vowel copies, and
    /// the 'consonant' articulations at "0.00" / "1.00" (a stale one is removed only when its
    /// name is 'consonant').
    mutating func applyLegacy(_ l: LegacyFields, pack: PhonemePack?) {
        let f = l.fields
        vowel = f["vowel"]
        startConsonant = f["startConsonant"]; startConsonantHindi = f["startConsonantHindi"]
        startConsonantIpa = f["startConsonantIpa"]; startConsonantEngTrans = f["startConsonantEngTrans"]
        endConsonant = f["endConsonant"]; endConsonantHindi = f["endConsonantHindi"]
        endConsonantIpa = f["endConsonantIpa"]; endConsonantEngTrans = f["endConsonantEngTrans"]
        // In memory only (not on the wire): the vowel's display copies, as the loader derives them.
        let v = pack?.legacyEntry(.vowels, vowel)
        vowelHindi = v?.hindi; vowelIpa = v?.ipa; vowelEngTrans = v?.engTrans
        for (key, art) in [("0.00", l.art0), ("1.00", l.art1)] {
            if articulations[key]?.name == "consonant" { articulations.removeValue(forKey: key) }
            if let art { articulations[key] = art }
        }
    }
}

// MARK: - Invariants

public extension Piece {

    /// conformance `check_invariants` on the effective syllables, minus `traj-uid-missing`:
    /// every trajectory in the model has a uniqueId (the loader assigns one), so that code
    /// comes from the load report, which reads the document as stored.
    func checkSyllableInvariants() -> (errors: [SyllableViolation], warnings: [SyllableViolation]) {
        var v: [SyllableViolation] = []
        func add(_ c: String, _ w: String) { v.append(SyllableViolation(code: c, location: w)) }
        let pack = self.pack
        for k in phraseGrid.indices {
            let eff = effectiveSyllables(track: k)
            // The entries of each phrase as stored: a phrase whose `syllables` this build can't
            // read (kept in `extra`) is checked from that raw value. nil = not an object.
            let entries: [[Syllable?]] = phraseGrid[k].indices.map { p in
                guard let raw = phraseGrid[k][p].extra["syllables"] else { return eff[p].map { $0 } }
                return (raw.arrayValue ?? []).map { $0.objectValue.map(Syllable.init(json:)) }
            }
            let anySyl = phraseGrid[k].indices.contains { p in
                if let raw = phraseGrid[k][p].extra["syllables"] { return SyllableTier.truthy(raw) }
                return !eff[p].isEmpty
            }
            var anchored = Set<String>()
            for (pi, ph) in phraseGrid[k].enumerated() {
                // syllable-malformed: a `syllables` value that is not a list (null is absent).
                if let raw = ph.extra["syllables"], !raw.isNull, raw.arrayValue == nil {
                    add("syllable-malformed", "track \(k) phrase \(pi) syllables")
                    continue
                }
                var idx: [String: (Int, Trajectory)] = [:]
                for (i, t) in ph.trajectoryGrid[0].enumerated() { idx[t.uniqueId] = (i, t) }
                var last = -1
                for (si, entry) in entries[pi].enumerated() {
                    let w = "track \(k) phrase \(pi) syllable \(si)"
                    // syllable-malformed: not an object, no non-empty string anchor.traj, or a
                    // lyric that is not an object.
                    guard let s = entry, let a = s.json["anchor"]?.objectValue, let traj = a["traj"]?.stringValue,
                          !traj.isEmpty, s.json["lyric"].map({ $0.objectValue != nil }) ?? true else {
                        add("syllable-malformed", w); continue
                    }
                    guard let (i, t) = idx[s.anchorTraj] else { add("anchor-missing", w); continue }
                    if t.id == 12 { add("anchor-silence", w) }
                    if i <= last { add("anchor-order", w) }
                    last = i
                    anchored.insert(s.anchorTraj)
                    if s.anchorT != 0 { add("anchor-t", w) }
                    guard let pack else { continue }
                    for (field, table, flag) in [("onset", pack.consonants, "onsetClusters"), ("coda", pack.codas, "codaClusters")] {
                        guard let raw = s.json[field], !raw.isNull else { continue }
                        guard let keys = PhonemeKeys.from(raw) else { add("key-unknown", w); continue }
                        if case .cluster = keys, !pack.flag(flag) { add("cluster-not-allowed", w) }
                        for key in keys.keys where table[key] == nil { add("key-unknown", w) }
                    }
                    let nuc = s.json["nucleus"].flatMap { $0.isNull ? nil : $0 }
                    if let nuc, nuc.stringValue.map({ pack.vowels[$0] == nil }) ?? true { add("key-unknown", w) }
                    // editors keep nucleus and lyric.vowel in sync; absent == null
                    let lyricVowel = s.json["lyric"]?["vowel"].flatMap { $0.isNull ? nil : $0 }
                    if nuc != lyricVowel { add("nucleus-lyric-mismatch", w) }
                    for obs in ["lyric", "sung"] {
                        if let ov = s.json[obs]?["vowel"], !ov.isNull,
                           ov.stringValue.map({ pack.vowels[$0] == nil }) ?? true { add("key-unknown", w) }
                    }
                    if let tone = s.json["tone"], !tone.isNull {
                        if !pack.flag("tones") { add("tone-not-allowed", w) }
                        else if tone.stringValue.map({ pack.tones[$0] == nil }) ?? true { add("key-unknown", w) }
                    }
                    if let finals = pack.finals {
                        if let fk = PhonemePack.finalKey(s) {
                            if let f = finals[fk] {
                                if f["syllabic"]?.boolValue == true, !pack.flag("syllabicNasals") { add("syllabic-not-allowed", w) }
                            } else {
                                add("final-unknown", w)
                            }
                        }  // a coda cluster: already reported as cluster-not-allowed
                    } else if nuc == nil, !pack.flag("nucleusOptional") {
                        add("nucleus-missing", w)
                    }
                }
            }
            let label = k < instrumentationLabels.count ? instrumentationLabels[k] : nil
            if anySyl, let label, !SyllableTier.vocalInstruments.contains(label) {
                add("track-not-vocal", "track \(k) (\(label))")
            }
            if anySyl {
                var prevSilent = true  // the track start counts as a silence
                for (pi, ph) in phraseGrid[k].enumerated() {
                    for (ti, t) in ph.trajectoryGrid[0].enumerated() {
                        if t.id != 12, prevSilent, !anchored.contains(t.uniqueId) {
                            add("unanchored-start", "track \(k) phrase \(pi) traj \(ti)")
                        }
                        prevSilent = t.id == 12
                    }
                }
            }
        }
        v.sort()
        return (v.filter { !SyllableTier.warningCodes.contains($0.code) },
                v.filter { SyllableTier.warningCodes.contains($0.code) })
    }
}

// MARK: - Write guard

public extension Piece {

    /// conformance `legacy_safe`: whether a pre-0.3.0 client may save this piece, i.e.
    /// dropping its syllables loses nothing because healing its legacy fields rebuilds them.
    /// The server enforces it on the stored document; `loadReport` holds the answer for the
    /// document as it arrived, and this function answers for the model as it is now.
    func legacySafe() -> (safe: Bool, reasons: [String]) {
        // A tier the guard cannot read: refuse rather than let an old client drop it (0.3.1).
        if checkSyllableInvariants().errors.contains(where: { $0.code == "syllable-malformed" }) {
            return (false, ["unreadable"])
        }
        var reasons = Set<String>()
        let pack = self.pack
        if pack?.id != PhonemePack.legacyPackID { reasons.insert("pack") }
        // The stored tier only: a phrase without `syllables` is a plain legacy phrase, which a
        // pre-0.3.0 save keeps as it is (`untiered-legacy`).
        let stored = phraseGrid.map { $0.map(\.syllables) }
        for track in stored {
            for case let list? in track {
                for s in list {
                    for f in s.json.keys where !SyllableTier.legacyHoldable.contains(f) { reasons.insert(f) }
                    if s.anchorT != 0 { reasons.insert("anchorT") }
                    for f in ["onset", "coda"] where s.json[f]?.arrayValue != nil { reasons.insert("cluster") }
                    if let pack, pack.id == PhonemePack.legacyPackID {
                        let checks: [(String?, [String: JSONValue])] = [
                            (s.json["onset"]?.stringValue, pack.consonants), (s.json["coda"]?.stringValue, pack.codas),
                            (s.json["nucleus"]?.stringValue, pack.vowels), (s.lyricVowel, pack.vowels),
                        ]
                        for (k, table) in checks {
                            if let k, let e = table[k], e["legacy"] == nil { reasons.insert("key") }
                        }
                    }
                }
            }
        }
        if reasons.isEmpty {
            var stripped = self
            for k in stripped.phraseGrid.indices {
                for p in stripped.phraseGrid[k].indices { stripped.phraseGrid[k][p].syllables = nil }
            }
            let rebuilt = stripped.healedSyllableGrid()
            let storedAll = stored + unmodelledTracks.map { t in (t.arrayValue ?? []).map { ph -> [Syllable]? in
                ph["syllables"].flatMap { $0.isNull ? nil : ($0.arrayValue ?? []).compactMap { $0.objectValue.map(Syllable.init(json:)) } }
            } }
            for (ta, tb) in zip(storedAll, rebuilt) {
                for (pa, pb) in zip(ta, tb) {
                    guard let pa else { continue }
                    // a stored tier the heal would not rebuild (a non-vocal track) is lost by
                    // an old client's save
                    guard let pb else { reasons.insert("boundary"); continue }
                    if pa.map(\.comparable) != pb.map(\.comparable) { reasons.insert("boundary") }
                }
            }
        }
        return (reasons.isEmpty, reasons.sorted())
    }
}

// MARK: - Re-homing

public extension Piece {

    /// conformance `rehome`: after a phrase split, merge or moved division, every syllable a
    /// track had in `before` moves to the phrase of that track that now holds its anchor
    /// trajectory, in trajectory order; syllables whose trajectory is gone are dropped.
    /// Returns the dropped anchors. Every phrase of `self` gets a list (as the reference does).
    @discardableResult
    mutating func rehomeSyllables(from before: Piece) -> [String] {
        var dropped: [String] = []
        for k in phraseGrid.indices {
            let old = k < before.phraseGrid.count ? before.phraseGrid[k] : []
            let pool = old.flatMap { $0.syllables ?? [] }
            dropped += distribute(pool, track: k, keepAbsent: false, dropOnSilence: false)
        }
        return dropped
    }

    /// Puts `pool` into the phrases of `track` that hold each anchor, in trajectory order.
    /// `keepAbsent`: a phrase without the key that receives nothing stays without it (flag off).
    @discardableResult
    internal mutating func distribute(_ pool: [Syllable], track k: Int, keepAbsent: Bool, dropOnSilence: Bool) -> [String] {
        var whereIs: [String: (Int, Int)] = [:]
        for (p, ph) in phraseGrid[k].enumerated() {
            guard !ph.hasUnreadableSyllables else { continue }
            for (i, t) in ph.trajectoryGrid[0].enumerated() where !(dropOnSilence && t.id == 12) {
                whereIs[t.uniqueId] = (p, i)
            }
        }
        var buckets = Array(repeating: [(Int, Syllable)](), count: phraseGrid[k].count)
        var dropped: [String] = []
        for s in pool {
            guard let (p, i) = whereIs[s.anchorTraj] else { dropped.append(s.anchorTraj); continue }
            buckets[p].append((i, s))
        }
        for p in phraseGrid[k].indices {
            // A stable sort: two syllables on one trajectory keep their order (and stay an
            // anchor-order violation rather than being silently merged).
            let sorted = buckets[p].enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
            if phraseGrid[k][p].hasUnreadableSyllables { continue }
            if keepAbsent, phraseGrid[k][p].syllables == nil, sorted.isEmpty, !(canCreateSyllables && isVocalTrack(k)) { continue }
            phraseGrid[k][p].syllables = sorted
        }
        return dropped
    }

    /// Run after every edit (from `settleAfterEdit`). On a track that carries the tier:
    /// re-homes its syllables to the phrases now holding their anchors (dropping those whose
    /// trajectory was deleted or became a silence), repairs every unanchored start by healing
    /// the run that starts there from its legacy fields (they are the tier's projection, so
    /// this is what the legacy model would have read), then re-projects.
    mutating func settleSyllables(track: Int? = nil) {
        for k in track.map({ [$0] }) ?? Array(phraseGrid.indices) where phraseGrid.indices.contains(k) {
            guard (canCreateSyllables && isVocalTrack(k)) || phraseGrid[k].contains(where: { $0.syllables != nil }) else { continue }
            let pool = phraseGrid[k].flatMap { $0.syllables ?? [] }
            distribute(pool, track: k, keepAbsent: true, dropOnSilence: true)
            // A stored tier on a non-vocal track is kept and re-homed, never repaired or projected.
            // Whether to repair is decided from the tier as it was BEFORE the edit: deleting the
            // track's only anchor leaves no syllables, yet the rest of its text must survive.
            // A track with phonetic data now also gets one (the heal would build syllables).
            if pack != nil, isVocalTrack(k), !pool.isEmpty || trackHasPhonetics(k) {
                repairUnanchoredStarts(track: k)
            }
            applySyllableProjection(track: k)
            recordSyllableCoverage(track: k)
        }
    }

    /// Notes which syllable covers each row-0 trajectory now (see `syllableCoverage`).
    internal mutating func recordSyllableCoverage(track: Int? = nil) {
        while syllableCoverage.count < phraseGrid.count { syllableCoverage.append([:]) }
        for k in track.map({ [$0] }) ?? Array(phraseGrid.indices) where phraseGrid.indices.contains(k) {
            var cover: [String: Syllable] = [:]
            let row = phraseGrid[k].map { $0.trajectoryGrid[0] }
            for span in syllableSpans(track: k).spans {
                for (p, i) in span.trajs { cover[row[p][i].uniqueId] = span.syllable }
            }
            syllableCoverage[k] = cover
        }
    }

    /// Heals a syllable at every non-silent trajectory that starts the track or follows a
    /// silence and has none, from the run's legacy fields, in phrases that carry the tier.
    internal mutating func repairUnanchoredStarts(track k: Int) {
        let anchored = Set(phraseGrid[k].flatMap { ($0.syllables ?? []).map(\.anchorTraj) })
        var prevSilent = true
        var runs: [(p: Int, from: Int, to: Int)] = []
        for (p, ph) in phraseGrid[k].enumerated() {
            let row = ph.trajectoryGrid[0]
            var i = 0
            while i < row.count {
                let t = row[i]
                if t.id != 12, prevSilent, !anchored.contains(t.uniqueId), ph.syllables != nil {
                    var j = i
                    while j + 1 < row.count, row[j + 1].id != 12, !anchored.contains(row[j + 1].uniqueId) { j += 1 }
                    runs.append((p, i, j))
                    prevSilent = false
                    i = j + 1
                    continue
                }
                prevSilent = t.id == 12
                i += 1
            }
        }
        let legacyPack = pack?.id == PhonemePack.legacyPackID
        let before = k < syllableCoverage.count ? syllableCoverage[k] : [:]
        for run in runs {
            let row = phraseGrid[k][run.p].trajectoryGrid[0]
            if legacyPack {
                // hindi-urdu: the legacy fields are the projection, so healing them reads the text.
                insertSyllables(SyllableTier.healPhrase(Array(row[run.from...run.to])), track: k, phraseIdx: run.p)
            } else {
                // Other packs keep their legacy fields empty by design, so a heal would read
                // nothing: continue the syllable that covered the run's start before the edit.
                insertSyllables([continuation(of: before[row[run.from].uniqueId], at: row[run.from].uniqueId, track: k)],
                                track: k, phraseIdx: run.p)
            }
        }
    }

    /// A syllable starting on `uid` that continues `covering` (copying its nucleus, lyric and
    /// tone, as `splitSyllable` does). Its coda too when `covering` no longer exists, since
    /// it was then the last of that syllable. With nothing to continue it is an empty
    /// syllable (lyric.vowel null).
    private func continuation(of covering: Syllable?, at uid: String, track k: Int) -> Syllable {
        var new = Syllable(anchor: uid, lyricVowel: nil, source: "pack")
        guard let s = covering else { return new }
        for f in ["nucleus", "lyric", "tone"] { if let v = s.json[f] { new.json[f] = v } }
        let alive = phraseGrid[k].contains { ($0.syllables ?? []).contains { $0.anchorTraj == s.anchorTraj } }
        if !alive, let coda = s.json["coda"] { new.json["coda"] = coda }
        return new
    }

    /// Gives newly made row-0 trajectories (drawn or pasted) the syllables the legacy model
    /// reads in them: wherever `firstTrajIdxs` over the trajectory before them and the new run
    /// starts a syllable, one is anchored there, healed from the run's own legacy fields.
    /// Without it a trajectory drawn onto the end of a sounding one would join that syllable,
    /// losing its own vowel and consonants and taking the previous coda. hindi-urdu pieces
    /// only (other packs have no legacy fields to read), on phrases that carry the tier.
    internal mutating func adoptNewTrajectories(track k: Int, uids: Set<String>, source: String) {
        guard isVocalTrack(k), pack?.id == PhonemePack.legacyPackID, !uids.isEmpty else { return }
        var flat: [(p: Int, t: Trajectory)] = []
        for (p, ph) in phraseGrid[k].enumerated() { for t in ph.trajectoryGrid[0] { flat.append((p, t)) } }
        var n = 0
        while n < flat.count {
            guard uids.contains(flat[n].t.uniqueId) else { n += 1; continue }
            let p = flat[n].p
            var m = n
            while m + 1 < flat.count, flat[m + 1].p == p, uids.contains(flat[m + 1].t.uniqueId) { m += 1 }
            defer { n = m + 1 }
            guard phraseGrid[k][p].syllables != nil else { continue }
            let run = flat[n...m].map(\.t)
            let prev = n > 0 ? [flat[n - 1].t] : []
            let starts = SyllableTier.firstTrajIdxs(prev + run).filter { $0 >= prev.count }.map { $0 - prev.count }
            var made: [Syllable] = []
            for (si, i) in starts.enumerated() {
                let stop = si + 1 < starts.count ? starts[si + 1] : run.count
                let span = run[i..<stop].prefix { $0.id != 12 }
                guard let first = span.first, let last = span.last else { continue }
                made.append(Syllable(anchor: first.uniqueId, onset: first.startConsonant, nucleus: first.vowel,
                                     coda: last.endConsonant, lyricVowel: first.vowel, source: source))
            }
            insertSyllables(made, track: k, phraseIdx: p)
        }
    }

    /// Adds syllables to a phrase's list, keeping it in trajectory order.
    internal mutating func insertSyllables(_ new: [Syllable], track k: Int, phraseIdx p: Int) {
        guard !new.isEmpty else { return }
        let order = Dictionary(phraseGrid[k][p].trajectoryGrid[0].enumerated().map { ($1.uniqueId, $0) },
                               uniquingKeysWith: { a, _ in a })
        let all = (phraseGrid[k][p].syllables ?? []) + new
        phraseGrid[k][p].syllables = all.enumerated()
            .sorted { (order[$0.element.anchorTraj] ?? Int.max, $0.offset) < (order[$1.element.anchorTraj] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// Moves the syllable that starts on `from` to start on `to` (a trajectory split off the
    /// front of its anchor took over the start).
    internal mutating func repointSyllableAnchor(track k: Int, from: String, to: String) {
        for p in phraseGrid[k].indices {
            guard var list = phraseGrid[k][p].syllables else { continue }
            for i in list.indices where list[i].anchorTraj == from { list[i].anchorTraj = to }
            phraseGrid[k][p].syllables = list
        }
    }

    /// Whether the phrase holding `loc` carries the tier (its legacy fields are projected):
    /// persisted syllables on a vocal track.
    func carriesSyllableTier(_ loc: TrajectoryLocation) -> Bool {
        loc.stringIdx == 0 && isVocalTrack(loc.track) && phraseGrid.indices.contains(loc.track)
            && phraseGrid[loc.track].indices.contains(loc.phraseIdx)
            && phraseGrid[loc.track][loc.phraseIdx].syllables != nil
    }
}
