// Syllable editing for every tradition (hindi-urdu, jyutping, kurmanji): the model operations
// of the web's lyric mode (idtap-platform piece.ts `setSyllableOnRun`, `setSyllableParts`,
// `moveSyllableStart`, `mergeSyllableIntoPrevious`; syllable-ui-design SPEC-provisional.md §8).
//
// A syllable is named by the uniqueId of the trajectory it starts on. Every operation throws
// `EditError.notEditable` with the reason when PROP-8 would break, and ends by settling the
// tier (re-homing, projection onto the legacy fields), so a caller can snapshot the Piece
// before the call and restore it to undo.

import Foundation

/// What a syllable edit did: the syllable to select now, and a note for the status line.
public struct SyllableEditOutcome: Equatable, Sendable {
    /// Anchor (trajectory uniqueId) of the syllable the edit made, changed, or left selected.
    public var anchor: String?
    public var note: String?
}

public extension Piece {

    /// One row-0 trajectory of a track in time order, across phrases.
    struct SyllableNote: Equatable, Sendable {
        public var uid: String
        public var phraseIdx: Int
        public var trajIdx: Int
        public var silent: Bool
        /// In a phrase whose stored `syllables` this build can't read: kept as stored.
        public var frozen: Bool
    }

    /// Every row-0 trajectory of `track`, silences included, in time order.
    func syllableNotes(track: Int) -> [SyllableNote] {
        guard phraseGrid.indices.contains(track) else { return [] }
        var out: [SyllableNote] = []
        for (p, ph) in phraseGrid[track].enumerated() {
            guard let row = ph.trajectoryGrid.first else { continue }
            for (i, t) in row.enumerated() {
                out.append(SyllableNote(uid: t.uniqueId, phraseIdx: p, trajIdx: i, silent: t.id == 12,
                                        frozen: ph.hasUnreadableSyllables))
            }
        }
        return out
    }

    /// Why syllables can't be edited on `track`, or nil when they can.
    func syllableEditingRefusal(track: Int) -> String? {
        guard phraseGrid.indices.contains(track) else { return "There is no such track." }
        guard syllableTierEnabled else { return "Set a tradition first (Edit Transcription ▸ Edit Tradition…)." }
        guard pack != nil else {
            return "This version of IDTAP has no \(TranscriptionSystem.phonology(system)) phoneme pack, so its syllables are kept as stored."
        }
        guard isVocalTrack(track) else { return "Syllables go on vocal tracks." }
        return nil
    }

    /// “x”: how a syllable is named in a status line or a refusal.
    static func syllableLabel(_ syl: Syllable?) -> String {
        let text = [syl?.romanization, syl?.orthography].compactMap { $0 }.first { !$0.isEmpty }
        return "“" + (text ?? "?") + "”"
    }

    /// The stored syllable that starts on `anchor`.
    func syllable(track: Int, anchor: String) -> Syllable? {
        guard phraseGrid.indices.contains(track) else { return nil }
        for ph in phraseGrid[track] {
            if let s = ph.syllables?.first(where: { $0.anchorTraj == anchor }) { return s }
        }
        return nil
    }

    /// The uniqueIds a syllable holds, from its start to the next start or a silence.
    func syllableExtent(track: Int, anchor: String) -> [String] {
        guard phraseGrid.indices.contains(track),
              let span = syllableSpans(track: track).spans.first(where: { $0.syllable.anchorTraj == anchor }) else { return [] }
        return span.trajs.map { phraseGrid[track][$0.p].trajectoryGrid[0][$0.i].uniqueId }
    }

    /// The syllable that holds the trajectory `uid` (it starts there or is held over it).
    func syllableHolding(track: Int, uid: String) -> Syllable? {
        guard phraseGrid.indices.contains(track) else { return nil }
        return syllableSpans(track: track).spans.first { span in
            span.trajs.contains { phraseGrid[track][$0.p].trajectoryGrid[0][$0.i].uniqueId == uid }
        }?.syllable
    }

    /// Syllables whose start lies in the run `firstUid…lastUid` and that making a syllable over
    /// the run would replace: those up to the run's first silence after its first sounding note.
    func syllablesReplaced(track: Int, from firstUid: String, to lastUid: String) -> [Syllable] {
        guard let r = syllableRun(track: track, firstUid, lastUid), let k = r.start else { return [] }
        return syllables(track: track, anchoredIn: r.notes[k...r.end].map(\.uid))
    }

    // MARK: - Operations

    /// Makes one syllable over a run of row-0 trajectories (in track order; it may cross
    /// phrase lines). The syllable starts on the run's first sounding trajectory. Syllables
    /// that started inside the run are replaced; one that was held on past the run's end
    /// starts just after the run instead, so it keeps its text. Where the run holds a silence,
    /// the syllable stops there and what follows the silence is left as it was.
    @discardableResult
    mutating func setSyllable(track: Int, from firstUid: String, to lastUid: String, parts: SyllableParts) throws -> SyllableEditOutcome {
        try requireSyllableEditing(track)
        guard let r = syllableRun(track: track, firstUid, lastUid) else { throw EditError.notEditable("Those notes are not on this track.") }
        let f = r.notes
        if f[r.a...r.b].contains(where: \.frozen) {
            throw EditError.notEditable("Part of this run is in a phrase whose stored syllables are damaged; it is kept as stored and cannot be edited.")
        }
        guard let k = r.start else { throw EditError.notEditable("A syllable cannot start on a silence.") }
        guard parts.hasSound else { throw EditError.notEditable("Pick or type a sound first: a syllable needs at least one.") }
        let e = r.end
        let inside = syllables(track: track, anchoredIn: f[k...e].map(\.uid))
        // The last replaced syllable, when it was held past the run: it restarts after the run.
        var keep: String?
        if let lastIn = inside.last, e + 1 < f.count {
            let next = f[e + 1]
            let extent = syllableExtent(track: track, anchor: lastIn.anchorTraj)
            if extent.contains(next.uid), !next.silent, !next.frozen, syllable(track: track, anchor: next.uid) == nil {
                keep = lastIn.anchorTraj
            }
        }
        var kept: Syllable?
        if let keep, var s = syllable(track: track, anchor: keep) {
            s.anchorTraj = f[e + 1].uid
            kept = s
        }
        let gone = Set(inside.map(\.anchorTraj))
        for p in phraseGrid[track].indices where phraseGrid[track][p].syllables != nil {
            phraseGrid[track][p].syllables?.removeAll { gone.contains($0.anchorTraj) }
        }
        var new = Syllable(anchor: f[k].uid, lyricVowel: nil, source: "human")
        var given = parts
        if given.wordStart == nil { given.wordStart = true }
        Self.writeSyllableParts(&new, given, pack: pack)
        insertSyllables([new], track: track, phraseIdx: f[k].phraseIdx)
        if let kept { insertSyllables([kept], track: track, phraseIdx: f[e + 1].phraseIdx) }
        settleSyllables(track: track)
        var note: String?
        if e < r.b {
            note = "\(Self.syllableLabel(new)) stops at the silence at note \(e + 2)."
        } else if let last = syllableExtent(track: track, anchor: new.anchorTraj).last,
                  let endK = f.firstIndex(where: { $0.uid == last }), endK > r.b {
            note = "\(Self.syllableLabel(new)) is held on to note \(endK + 1) until the next syllable starts."
        }
        return SyllableEditOutcome(anchor: new.anchorTraj, note: note)
    }

    /// Picked or typed parts for an existing syllable (`lyric.source` becomes human).
    @discardableResult
    mutating func setSyllableParts(track: Int, anchor: String, parts: SyllableParts) throws -> SyllableEditOutcome {
        try requireSyllableEditing(track)
        guard syllable(track: track, anchor: anchor) != nil else {
            throw EditError.notEditable("That syllable cannot be edited here (it is stored in a damaged phrase, or gone).")
        }
        var note: String?
        let pack = self.pack
        updateSyllable(anchor: anchor, track: track) { note = Self.writeSyllableParts(&$0, parts, pack: pack) }
        settleSyllables(track: track)
        return SyllableEditOutcome(anchor: anchor, note: note)
    }

    /// Moves a syllable's start one trajectory left (-1) or right (+1); the neighbour grows or
    /// shrinks. Refused where PROP-8 would break: a start right after a silence (or the track's
    /// first note) cannot move right (unanchored-start), no start on a silence, none onto or
    /// past a neighbour's.
    @discardableResult
    mutating func moveSyllableStart(track: Int, anchor: String, by dir: Int) throws -> SyllableEditOutcome {
        try requireSyllableEditing(track)
        let f = syllableNotes(track: track)
        guard dir == 1 || dir == -1, syllable(track: track, anchor: anchor) != nil,
              let k = f.firstIndex(where: { $0.uid == anchor }) else {
            throw EditError.notEditable("That syllable cannot be edited here.")
        }
        let nk = k + dir
        let mandatory = k == 0 || f[k - 1].silent
        if mandatory, dir > 0 {
            throw EditError.notEditable("The first note after a silence must start a syllable, so this start cannot move right.")
        }
        guard f.indices.contains(nk), !f[nk].silent else {
            throw EditError.notEditable(dir < 0 ? "A syllable cannot reach back across a silence." : "A syllable cannot start on a silence.")
        }
        if f[nk].frozen || f[k].frozen { throw EditError.notEditable("The neighbouring phrase is kept as stored and cannot be edited.") }
        if let other = syllable(track: track, anchor: f[nk].uid) {
            throw EditError.notEditable("That note already starts \(Self.syllableLabel(other)).")
        }
        // Moving right past the end of the syllable's own notes would land on the next start,
        // which the check above refuses; a silence is refused before it.
        var moved: Syllable?
        for p in phraseGrid[track].indices {
            guard var list = phraseGrid[track][p].syllables, let i = list.firstIndex(where: { $0.anchorTraj == anchor }) else { continue }
            moved = list.remove(at: i)
            phraseGrid[track][p].syllables = list
            break
        }
        guard var s = moved else { throw EditError.notEditable("That syllable cannot be edited here.") }
        s.anchorTraj = f[nk].uid
        insertSyllables([s], track: track, phraseIdx: f[nk].phraseIdx)
        settleSyllables(track: track)
        return SyllableEditOutcome(anchor: s.anchorTraj, note: nil)
    }

    /// Removes a syllable; its notes join the previous syllable. Refused for the first
    /// syllable after a silence, which has no previous one to join.
    @discardableResult
    mutating func mergeSyllableIntoPrevious(track: Int, anchor: String) throws -> SyllableEditOutcome {
        try requireSyllableEditing(track)
        let f = syllableNotes(track: track)
        guard let syl = syllable(track: track, anchor: anchor), let k = f.firstIndex(where: { $0.uid == anchor }) else {
            throw EditError.notEditable("That syllable cannot be edited here.")
        }
        if k == 0 || f[k - 1].silent {
            throw EditError.notEditable("\(Self.syllableLabel(syl)) follows a silence, so it has no previous syllable to join.")
        }
        if f[k - 1].frozen { throw EditError.notEditable("The previous phrase is kept as stored and cannot be edited.") }
        let previous = syllableHolding(track: track, uid: f[k - 1].uid)
        for p in phraseGrid[track].indices where phraseGrid[track][p].syllables != nil {
            phraseGrid[track][p].syllables?.removeAll { $0.anchorTraj == anchor }
        }
        settleSyllables(track: track)
        return SyllableEditOutcome(anchor: previous?.anchorTraj,
                                   note: previous.map { "\(Self.syllableLabel(syl)) joined \(Self.syllableLabel($0))." })
    }

    // MARK: - Writing parts

    /// Writes parts onto a syllable (spec §5.4, §6.4): the keys; `lyric.vowel` = nucleus with
    /// source human; romanization regenerated from the keys. Orthography: Hindi keeps typed
    /// Devanagari, and a change of keys without new Devanagari clears it (it would no longer
    /// match); Kurmanji's is the romanization; Cantonese's comes only from the character box.
    /// Returns a note when something was cleared.
    @discardableResult
    internal static func writeSyllableParts(_ syl: inout Syllable, _ parts: SyllableParts, pack: PhonemePack?) -> String? {
        let before = [syl.json["onset"], syl.json["nucleus"], syl.json["coda"], syl.json["tone"]]
        syl.onset = parts.onset.flatMap { $0.keys.isEmpty ? nil : $0 }
        syl.coda = parts.coda.flatMap { $0.keys.isEmpty ? nil : $0 }
        syl.json["tone"] = parts.tone.map(JSONValue.string)
        syl.setVowel(parts.nucleus, source: "human")
        let roman = pack?.romanization(of: syl)
        syl.json["romanization"] = roman.map(JSONValue.string)
        let keysChanged = before != [syl.json["onset"], syl.json["nucleus"], syl.json["coda"], syl.json["tone"]]
        var note: String?
        let packID = pack?.id
        if packID == "kurmanji" {
            syl.json["orthography"] = roman.map(JSONValue.string)
        } else if let o = parts.orthography {
            syl.json["orthography"] = o.isEmpty ? nil : .string(o)
        } else if packID == "hindi-urdu", keysChanged, syl.orthography != nil {
            syl.json["orthography"] = nil
            note = "The typed Devanagari no longer matched, so it was cleared."
        }
        if let w = parts.wordStart { syl.json["wordStart"] = w ? .bool(true) : nil }
        return note
    }

    // MARK: - Helpers

    private mutating func requireSyllableEditing(_ track: Int) throws {
        if let why = syllableEditingRefusal(track: track) { throw EditError.notEditable(why) }
        // Phrases whose syllables are only an in-memory heal so far: persist the heal, so the
        // edit lands on the tier.
        if phraseGrid[track].contains(where: { $0.syllables == nil && !$0.hasUnreadableSyllables }) {
            persistHealedSyllables()
        }
    }

    /// A run in track order: `a…b` as given (either order), `start` its first sounding note,
    /// `end` the last note before the first silence after `start` (or `b`).
    private func syllableRun(track: Int, _ firstUid: String, _ lastUid: String)
        -> (notes: [SyllableNote], a: Int, b: Int, start: Int?, end: Int)? {
        let f = syllableNotes(track: track)
        guard var a = f.firstIndex(where: { $0.uid == firstUid }), var b = f.firstIndex(where: { $0.uid == lastUid }) else { return nil }
        if a > b { swap(&a, &b) }
        guard let k = (a...b).first(where: { !f[$0].silent }) else { return (f, a, b, nil, b) }
        let e = ((k...b).first(where: { f[$0].silent }) ?? (b + 1)) - 1
        return (f, a, b, k, e)
    }

    /// The stored syllables that start on one of `uids`, in the order of `uids`.
    private func syllables(track: Int, anchoredIn uids: [String]) -> [Syllable] {
        var byAnchor: [String: Syllable] = [:]
        for ph in phraseGrid[track] { for s in ph.syllables ?? [] { byAnchor[s.anchorTraj] = s } }
        return uids.compactMap { byAnchor[$0] }
    }
}
