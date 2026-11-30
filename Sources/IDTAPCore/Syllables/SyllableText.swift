// Typed text <-> syllable keys, per phoneme pack, and the pack tables in the order a picker
// shows them. A port of idtap-platform `shared/syllableText.ts` (itself from the syllable-entry
// v2 prototype, syllable-ui-design SPEC-provisional.md §5–§6), read against the bundled packs.
//
// Keys are the source of truth: romanization is regenerated from them (`romanization(of:)`);
// orthography is whatever the person typed. Pure functions: no model objects, no UI.

import Foundation

/// The parts of a syllable an editor writes (spec §5.4). `nil` leaves a slot empty.
public struct SyllableParts: Equatable, Sendable {
    public var onset: PhonemeKeys?
    public var nucleus: String?
    public var coda: PhonemeKeys?
    public var tone: String?
    /// Typed script (Devanagari, a Han character). nil = not given (kept or cleared by the
    /// rules of `Piece.writeSyllableParts`); "" = remove it.
    public var orthography: String?
    /// nil = leave as it is.
    public var wordStart: Bool?

    public init(onset: PhonemeKeys? = nil, nucleus: String? = nil, coda: PhonemeKeys? = nil, tone: String? = nil,
                orthography: String? = nil, wordStart: Bool? = nil) {
        self.onset = onset; self.nucleus = nucleus; self.coda = coda; self.tone = tone
        self.orthography = orthography; self.wordStart = wordStart
    }

    /// The parts a stored syllable has (orthography and wordStart not given, so a write of
    /// these parts keeps them).
    public init(of syl: Syllable) {
        self.init(onset: syl.onset, nucleus: syl.nucleus, coda: syl.coda, tone: syl.tone)
    }

    /// Whether any sound is set (a syllable needs at least one to be created).
    public var hasSound: Bool {
        !(onset?.keys.isEmpty ?? true) || nucleus != nil || !(coda?.keys.isEmpty ?? true) || tone != nil
    }
}

/// A problem with typed text (`code` is the invariant's code where one applies) or a note
/// about it (a dropped nukta).
public struct SyllableTextNote: Equatable, Sendable {
    public var code: String
    public var message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

public struct ParsedSyllable: Equatable, Sendable {
    public var parts: SyllableParts
    public var errors: [SyllableTextNote] = []
    public var notes: [SyllableTextNote] = []
}

// MARK: - Table order

public extension PhonemePack {

    /// The keys of `table` in the pack's own order (the order a picker lists them in). The
    /// parsed pack is a dictionary, which has no order, so this is read from the pack's bytes.
    func orderedKeys(_ table: Table) -> [String] {
        let name: String
        switch table {
        case .consonants: name = "consonants"
        case .vowels: name = "vowels"
        case .codas: name = json["codas"]?.stringValue == "consonants" ? "consonants" : "codas"
        case .tones: name = "tones"
        }
        let known = self.table(table)
        let ordered = (Self.tableOrder[id]?[name] ?? []).filter { known[$0] != nil }
        // A pack that was not bundled (built in a test): a stable order all the same.
        return ordered.count == known.count ? ordered : known.keys.sorted()
    }

    /// pack id -> table name -> keys in file order, for every bundled pack.
    private static let tableOrder: [String: [String: [String]]] = {
        var out: [String: [String: [String]]] = [:]
        for id in bundled.keys {
            guard let data = bundledData(id) else { continue }
            out[id] = data.withUnsafeBytes { raw -> [String: [String]] in
                var s = JSONScanner(bytes: raw.bindMemory(to: UInt8.self))
                return (try? s.topLevelTableKeys()) ?? [:]
            }
        }
        return out
    }()
}

extension JSONScanner {
    /// For a document that is an object: the keys of each member that is itself an object, in
    /// the order they are written.
    mutating func topLevelTableKeys() throws -> [String: [String]] {
        var out: [String: [String]] = [:]
        try eachMember { s, key in
            if s.i < s.bytes.count, s.bytes[s.i] == UInt8(ascii: "{") {
                var keys: [String] = []
                try s.eachMember { inner, k in keys.append(k); _ = try inner.parseValue() }
                out[key] = keys
            } else {
                _ = try s.parseValue()
            }
        }
        return out
    }

    /// Walks the object at the cursor, calling `body` with the cursor on each member's value.
    private mutating func eachMember(_ body: (inout JSONScanner, String) throws -> Void) throws {
        skipWhitespace()
        guard i < bytes.count, bytes[i] == UInt8(ascii: "{") else { throw JSONError.malformed("expected an object at \(i)") }
        i += 1
        skipWhitespace()
        if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return }
        while true {
            skipWhitespace()
            let key = try parseString()
            skipWhitespace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw JSONError.malformed("expected ':' at \(i)") }
            i += 1
            skipWhitespace()
            try body(&self, key)
            skipWhitespace()
            guard i < bytes.count else { throw JSONError.malformed("unterminated object") }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            if bytes[i] == UInt8(ascii: "}") { i += 1; return }
            throw JSONError.malformed("expected ',' or '}' at \(i)")
        }
    }
}

// MARK: - Romanization and script (derived from the keys)

public extension PhonemePack {

    /// A hindi-urdu consonant key carries the inherent a (ka, kha, ṇa); the letter is the key
    /// without it.
    static func hindiLetter(_ key: String) -> String { String(key.dropLast()) }

    /// Romanization regenerated from the keys (spec Q4), or nil when there is nothing to
    /// write (or, in Jyutping, when nucleus + coda is not one of the pack's finals).
    func romanization(onset: PhonemeKeys?, nucleus: String?, coda: PhonemeKeys?, tone: String?) -> String? {
        let on = onset?.keys ?? [], co = coda?.keys ?? []
        switch id {
        case "jyutping":
            guard co.count <= 1, on.count <= 1 else { return nil }
            let fk = (nucleus ?? "") + (co.first ?? "")
            guard finals?[fk] != nil else { return nil }
            return (on.first ?? "") + fk + (tone ?? "")
        case "hindi-urdu":
            let nu = nucleus.flatMap { $0 == "_" ? nil : $0 } ?? ""
            let r = on.map(Self.hindiLetter).joined() + nu + co.map(Self.hindiLetter).joined()
            return r.isEmpty ? nil : r
        default:
            let r = on.joined() + (nucleus ?? "") + co.joined()
            return r.isEmpty ? nil : r
        }
    }

    func romanization(of parts: SyllableParts) -> String? {
        romanization(onset: parts.onset, nucleus: parts.nucleus, coda: parts.coda, tone: parts.tone)
    }

    func romanization(of syl: Syllable) -> String? {
        romanization(onset: syl.onset, nucleus: syl.nucleus, coda: syl.coda, tone: syl.tone)
    }

    /// Devanagari vowel signs. The pack lists independent vowels and consonants only, so they
    /// are here, for DISPLAY and for reading typed Devanagari; never stored.
    static let matra: [String: String] = [
        "a": "", "ā": "ा", "i": "ि", "ī": "ी", "u": "ु", "ū": "ू", "ē": "े", "ai": "ै", "ō": "ो", "au": "ौ",
    ]
    internal static let virama = "्"
    internal static let nukta = "़"

    /// Devanagari for display, derived from the keys of a hindi-urdu syllable (never stored).
    func devanagari(onset: PhonemeKeys?, nucleus: String?, coda: PhonemeKeys?) -> String {
        func cd(_ k: String) -> String { consonants[k]?["display"]?["Deva"]?.stringValue ?? "?" }
        let on = onset?.keys ?? [], co = coda?.keys ?? []
        var s = ""
        if !on.isEmpty {
            s += on.map(cd).joined(separator: Self.virama)
            s += nucleus.map { Self.matra[$0] ?? "" } ?? Self.virama
        } else if let nucleus {
            s += vowels[nucleus]?["display"]?["Deva"]?.stringValue ?? "?"
        }
        s += co.map(cd).joined(separator: Self.virama)
        return s
    }
}

// MARK: - Parsing typed text

public extension PhonemePack {

    /// Typed text -> syllables. Hindi accepts ISO 15919 (bā, kha; plain e / o read as ē / ō) or
    /// Devanagari (बा); Jyutping accepts romanization with tone digits (si1) and Han characters,
    /// paired in order; Kurmanji accepts its Latin spelling (rr is one key). A space, hyphen,
    /// · or . separates syllables; inside a word they are found by their vowels.
    func parseSyllableText(_ raw: String) -> [ParsedSyllable] {
        let text = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        if id == "jyutping" { return parseJyutpingText(text) }
        var out: [ParsedSyllable] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            for (pi, part) in word.split(separator: "-").enumerated() {
                var errors: [SyllableTextNote] = [], notes: [SyllableTextNote] = []
                var w = String(part)
                var typedScript: String?
                if id == "hindi-urdu" {
                    if Self.isDevanagari(w) { typedScript = w; w = devanagariToISO(w, notes: &notes) }
                } else {
                    typedScript = w
                    w = w.lowercased()
                }
                let syls = Self.syllables(from: tokens(of: w, errors: &errors), kurmanji: id == "kurmanji")
                for (i, s) in syls.enumerated() {
                    var parts = SyllableParts(onset: Self.keys(s.on), nucleus: s.nu, coda: Self.keys(s.co))
                    if pi == 0 && i == 0 { parts.wordStart = true }
                    // the typed spelling is kept only when it is one syllable
                    if let typedScript, syls.count == 1 { parts.orthography = typedScript }
                    var errs = errors
                    if s.nu == nil, !flag("nucleusOptional") { errs.append(.init("nucleus-missing", "no vowel")) }
                    if (s.on.count > 1 && !flag("onsetClusters")) || (s.co.count > 1 && !flag("codaClusters")) {
                        errs.append(.init("cluster-not-allowed", "\(id) allows no clusters"))
                    }
                    out.append(ParsedSyllable(parts: parts, errors: errs, notes: notes))
                }
                // letters that made no syllable at all (every one unknown)
                if syls.isEmpty, !errors.isEmpty { out.append(ParsedSyllable(parts: SyllableParts(), errors: errors, notes: notes)) }
            }
        }
        return out
    }

    private static func keys(_ ks: [String]) -> PhonemeKeys? {
        ks.isEmpty ? nil : ks.count == 1 ? .single(ks[0]) : .cluster(ks)
    }

    static func isDevanagari(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
    }

    // MARK: Tokens

    private enum Token { case consonant(key: String), vowel(key: String), boundary }

    private func tokens(of word: String, errors: inout [SyllableTextNote]) -> [Token] {
        let chars = Array(word.precomposedStringWithCanonicalMapping)
        var out: [Token] = []
        if id == "hindi-urdu" {
            // vowels: pack keys, plus plain e / o for the long ones; longest first, so ai wins over a
            var vows: [([Character], String)] = orderedKeys(.vowels).filter { $0 != "_" }.map { (Array($0), $0) }
            vows += [(["e"], "ē"), (["o"], "ō")]
            vows.sort { $0.0.count > $1.0.count }
            // consonants: the key without its inherent a; longest first, so kha wins over ka
            let cons: [([Character], String)] = orderedKeys(.consonants).map { (Array(Self.hindiLetter($0)), $0) }
                .sorted { $0.0.count > $1.0.count }
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if c == "·" || c == "." { out.append(.boundary); i += 1; continue }
                func match(_ table: [([Character], String)]) -> (key: String, len: Int)? {
                    for (letters, key) in table where !letters.isEmpty && i + letters.count <= chars.count
                        && Array(chars[i..<(i + letters.count)]) == letters { return (key, letters.count) }
                    return nil
                }
                if let m = match(vows) { out.append(.vowel(key: m.key)); i += m.len }
                else if let m = match(cons) { out.append(.consonant(key: m.key)); i += m.len }
                else { errors.append(.init("key-unknown", "“\(c)” is not a hindi-urdu letter")); i += 1 }
            }
            return out
        }
        // kurmanji: the pack keys are the letters (and rr). A Character keeps a combining mark
        // on its letter (ç̱), and compares by canonical equivalence.
        let vowelKeys = Set(vowels.keys), consonantKeys = Set(consonants.keys)
        var i = 0
        while i < chars.count {
            let c = String(chars[i])
            defer { i += 1 }
            if c == "·" || c == "." { out.append(.boundary); continue }
            if c == "r", i + 1 < chars.count, chars[i + 1] == "r", consonantKeys.contains("rr") {
                out.append(.consonant(key: "rr")); i += 1; continue
            }
            if let k = vowelKeys.first(where: { $0 == c }) { out.append(.vowel(key: k)) }
            else if let k = consonantKeys.first(where: { $0 == c }) { out.append(.consonant(key: k)) }
            else { errors.append(.init("key-unknown", "“\(c)” is not a \(id) letter")) }
        }
        return out
    }

    /// Tokens -> syllables: one vowel each; between two vowels the first consonant closes the
    /// syllable and the rest open the next (a single one opens the next); Kurmanji keeps a
    /// final xw together as the next onset.
    private static func syllables(from toks: [Token], kurmanji: Bool) -> [(on: [String], nu: String?, co: [String])] {
        var chunks: [[(vowel: Bool, key: String)]] = [[]]
        for t in toks {
            switch t {
            case .boundary: chunks.append([])
            case .consonant(let k): chunks[chunks.count - 1].append((false, k))
            case .vowel(let k): chunks[chunks.count - 1].append((true, k))
            }
        }
        var res: [(on: [String], nu: String?, co: [String])] = []
        for ch in chunks where !ch.isEmpty {
            let vi = ch.indices.filter { ch[$0].vowel }
            guard !vi.isEmpty else { res.append((ch.map(\.key), nil, [])); continue }
            var sy: [(on: [String], nu: String?, co: [String])] = vi.map { ([], ch[$0].key, []) }
            sy[0].on = ch[..<vi[0]].map(\.key)
            for n in 0..<(vi.count - 1) {
                let cs = ch[(vi[n] + 1)..<vi[n + 1]].map(\.key)
                if cs.count <= 1 { sy[n + 1].on = cs; continue }
                var cut = 1
                if kurmanji, cs[cs.count - 2] == "x", cs[cs.count - 1] == "w" { cut = cs.count - 2 }
                if cut < 1, !(kurmanji && cs.count == 2) { cut = 1 }
                sy[n].co = Array(cs[..<cut])
                sy[n + 1].on = Array(cs[cut...])
            }
            sy[sy.count - 1].co = ch[(vi[vi.count - 1] + 1)...].map(\.key)
            res += sy
        }
        return res
    }

    // MARK: Devanagari

    private func devanagariToISO(_ word: String, notes: inout [SyllableTextNote]) -> String {
        var devC: [String: String] = [:], devV: [String: String] = [:], devM: [String: String] = [:]
        for k in orderedKeys(.consonants) {
            if let d = consonants[k]?["display"]?["Deva"]?.stringValue, devC[d] == nil { devC[d] = Self.hindiLetter(k) }
        }
        for k in orderedKeys(.vowels) where k != "_" {
            if let d = vowels[k]?["display"]?["Deva"]?.stringValue { devV[d] = k }
        }
        for (k, m) in Self.matra where !m.isEmpty { devM[m] = k }
        // by scalar: a consonant and its vowel sign are one Character
        let ch = word.unicodeScalars.map { String($0) }
        var out = ""
        var i = 0
        while i < ch.count {
            let c = ch[i]
            if let letter = devC[c] {
                out += letter
                var j = i + 1
                if j < ch.count, ch[j] == Self.nukta {
                    notes.append(.init("nukta-dropped", "nukta dropped: the pack has no क़ ज़ फ़ keys")); j += 1
                }
                if j < ch.count, let v = devM[ch[j]] { out += v; i = j }
                else if j < ch.count, ch[j] == Self.virama { i = j }
                else { i = j - 1; out += "a" }
            } else if let v = devV[c] {
                out += v
            } else if c == "ं" || c == "ँ" {
                notes.append(.init("nasal-dropped", "nasalisation dropped: the pack has no anusvāra or candrabindu"))
            } else {
                notes.append(.init("not-read", "“\(c)” not read"))
            }
            i += 1
        }
        return out
    }

    // MARK: Jyutping

    private static let jyutpingOnsets = ["gw", "kw", "ng", "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "w", "z", "c", "s", "j"]

    private func parseJyutping(_ tok: String) -> ParsedSyllable {
        var body = tok
        var parts = SyllableParts()
        var notes: [SyllableTextNote] = []
        if let last = body.last, ("1"..."6").contains(last) { parts.tone = String(last); body.removeLast() }
        else { notes.append(.init("tone-missing", "no tone digit")) }
        guard !body.isEmpty, body.allSatisfy({ ("a"..."z").contains($0) }) else {
            return ParsedSyllable(parts: SyllableParts(), errors: [.init("key-unknown", "“\(tok)” is not Jyutping")], notes: notes)
        }
        let finals = self.finals ?? [:]
        var onset = ""
        if !(finals[body]?["syllabic"]?.boolValue ?? false) {
            onset = Self.jyutpingOnsets.first { body.hasPrefix($0) && body.count > $0.count } ?? ""
        }
        let fin = String(body.dropFirst(onset.count))
        guard let f = finals[fin] else {
            return ParsedSyllable(parts: parts, errors: [.init("final-unknown", "“\(fin)” is not one of the pack's finals")], notes: notes)
        }
        if !onset.isEmpty { parts.onset = .single(onset) }
        parts.nucleus = f["nucleus"]?.stringValue
        parts.coda = f["coda"]?.stringValue.map(PhonemeKeys.single)
        return ParsedSyllable(parts: parts, notes: notes)
    }

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
                || (0x20000...0x2FA1F).contains(s.value) || (0xF900...0xFAFF).contains(s.value)
        }
    }

    private func parseJyutpingText(_ text: String) -> [ParsedSyllable] {
        let han = text.filter(Self.isHan).map(String.init)
        let latin = String(text.map { Self.isHan($0) ? " " : $0 }).lowercased()
        var out: [ParsedSyllable] = []
        for w in latin.split(whereSeparator: \.isWhitespace) {
            // letters then an optional tone digit, repeated: "sik6faan6" is two syllables
            var toks: [String] = []
            var cur = ""
            for c in w {
                if ("a"..."z").contains(c) { cur.append(c) }
                else if ("1"..."6").contains(c), !cur.isEmpty { cur.append(c); toks.append(cur); cur = "" }
                else { cur.append(c) }
            }
            if !cur.isEmpty { toks.append(cur) }
            for (i, t) in toks.enumerated() {
                var p = parseJyutping(t)
                if i == 0 { p.parts.wordStart = true }
                out.append(p)
            }
        }
        if out.isEmpty, !han.isEmpty {
            return han.map {
                ParsedSyllable(parts: SyllableParts(orthography: $0, wordStart: true),
                               errors: [.init("needs-romanization", "a character without Jyutping")])
            }
        }
        for i in out.indices where i < han.count { out[i].parts.orthography = han[i] }
        if !han.isEmpty, han.count != out.count {
            for i in out.indices {
                out[i].notes.append(.init("pairing", "\(han.count) characters for \(out.count) syllables; paired in order"))
            }
        }
        return out
    }
}
