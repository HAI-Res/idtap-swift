import Foundation
import IDTAPCore

// The syllable editor's state and actions (the Syllables panel). It works from the ordinary
// selection in Select: the selected notes of the edited track are a run, read from the first
// selected note to the last. A run that begins where a syllable starts and stays inside that
// syllable edits it; any other run makes a new syllable over its notes. Every change is one
// undo step. Behaviour follows the web's lyric mode (syllable-ui-design SPEC-provisional.md).

extension DocumentSession {

    /// What the Syllables panel is editing, from the selection.
    enum SyllableTarget: Equatable {
        /// Syllables can't be edited here; why.
        case unavailable(String)
        /// Nothing on the edited track is selected.
        case nothing
        /// The selected notes, to become one syllable. `replaces`: syllables that start in the
        /// run. `heldBy`: the syllable the run's first note belongs to now, if it only holds it.
        case run(first: String, last: String, noteCount: Int, firstNote: Int, replaces: [Syllable], heldBy: Syllable?)
        /// An existing syllable (the selection starts on it and stays inside it). `extent`: the
        /// notes it holds; `index` of `count` on the track.
        case syllable(Syllable, extent: [String], firstNote: Int, index: Int, count: Int)
    }

    var syllableTarget: SyllableTarget {
        guard let model = piece?.model else { return .unavailable("Open a transcription to edit its syllables.") }
        let track = editingTrack
        if let why = model.syllableEditingRefusal(track: track) { return .unavailable(why) }
        let notes = model.syllableNotes(track: track)
        let picked = notes.indices.filter { selection.contains(notes[$0].uid) }
        guard let a = picked.first, let b = picked.last else { return .nothing }
        let k = (a...b).first { !notes[$0].silent } ?? a
        if let syl = model.syllable(track: track, anchor: notes[k].uid) {
            let extent = model.syllableExtent(track: track, anchor: syl.anchorTraj)
            if extent.contains(notes[b].uid) || b == k {
                let all = model.syllableSpans(track: track).spans.map(\.syllable.anchorTraj)
                return .syllable(syl, extent: extent, firstNote: k + 1, index: (all.firstIndex(of: syl.anchorTraj) ?? 0) + 1, count: all.count)
            }
        }
        let held = model.syllableHolding(track: track, uid: notes[k].uid)
        return .run(first: notes[a].uid, last: notes[b].uid, noteCount: b - a + 1, firstNote: a + 1,
                    replaces: model.syllablesReplaced(track: track, from: notes[a].uid, to: notes[b].uid),
                    heldBy: held?.anchorTraj == notes[k].uid ? nil : held)
    }

    /// The parts of the syllable being edited (empty for a run).
    var syllableTargetParts: SyllableParts {
        if case .syllable(let s, _, _, _, _) = syllableTarget { return SyllableParts(of: s) }
        return SyllableParts()
    }

    // MARK: Writing

    /// Writes `parts`: onto the selected syllable, or as a new syllable over the selected run
    /// (which then becomes the selection). Returns whether it was written.
    @discardableResult
    func commitSyllable(_ parts: SyllableParts) -> Bool {
        let track = editingTrack
        var outcome: SyllableEditOutcome?
        switch syllableTarget {
        case .unavailable(let why):
            lastEditMessage = why
            return false
        case .nothing:
            lastEditMessage = "Select the notes of the syllable first."
            return false
        case .run(let first, let last, _, _, _, _):
            applyEdit("Syllable", track: track, phrases: phrases(of: [first, last], track: track)) {
                outcome = try $0.setSyllable(track: track, from: first, to: last, parts: parts)
            }
            guard let outcome, let anchor = outcome.anchor, let model = piece?.model else { return false }
            // The new syllable is selected: its notes inside the run.
            let run = runUIDs(from: first, to: last, track: track)
            let extent = Set(model.syllableExtent(track: track, anchor: anchor))
            let mine = run.filter(extent.contains)
            selection = Set(mine.isEmpty ? [anchor] : mine)
        case .syllable(let syl, _, _, _, _):
            let anchor = syl.anchorTraj
            applyEdit("Syllable", track: track, phrases: phrases(of: [anchor], track: track)) {
                outcome = try $0.setSyllableParts(track: track, anchor: anchor, parts: parts)
            }
            guard outcome != nil else { return false }
        }
        if let note = outcome?.note { lastEditMessage = note }
        return true
    }

    /// Shift+← / →: the selected syllable starts one note earlier or later.
    func moveSyllableStart(by dir: Int) {
        guard case .syllable(let syl, _, _, _, _) = syllableTarget else { return }
        let track = editingTrack, anchor = syl.anchorTraj
        var outcome: SyllableEditOutcome?
        applyEdit(dir < 0 ? "Syllable starts earlier" : "Syllable starts later", track: track, phrases: phrases(of: [anchor], track: track)) {
            outcome = try $0.moveSyllableStart(track: track, anchor: anchor, by: dir)
        }
        if let a = outcome?.anchor { selectSyllable(anchor: a) }
    }

    /// The selected syllable is removed and its notes join the one before it.
    func mergeSyllableIntoPrevious() {
        guard case .syllable(let syl, _, _, _, _) = syllableTarget else { return }
        let track = editingTrack, anchor = syl.anchorTraj
        var outcome: SyllableEditOutcome?
        applyEdit("Merge syllable", track: track, phrases: phrases(of: [anchor], track: track)) {
            outcome = try $0.mergeSyllableIntoPrevious(track: track, anchor: anchor)
        }
        guard let outcome else { return }
        if let a = outcome.anchor { selectSyllable(anchor: a) }
        if let note = outcome.note { lastEditMessage = note }
    }

    // MARK: Selection

    /// Selects every note a syllable holds.
    func selectSyllable(anchor: String) {
        guard let model = piece?.model else { return }
        let extent = model.syllableExtent(track: editingTrack, anchor: anchor)
        selection = Set(extent.isEmpty ? [anchor] : extent)
        showNote(anchor)
    }

    /// The syllable before or after the one selected (or the one holding the selected notes).
    func selectAdjacentSyllable(_ dir: Int) {
        guard let model = piece?.model else { return }
        let track = editingTrack
        let anchors = model.syllableSpans(track: track).spans.map(\.syllable.anchorTraj)
        guard !anchors.isEmpty else { lastEditMessage = "This track has no syllables yet."; return }
        let notes = model.syllableNotes(track: track)
        let here = notes.first { selection.contains($0.uid) && !$0.silent }?.uid
        let current = here.flatMap { model.syllableHolding(track: track, uid: $0)?.anchorTraj }
        guard let current, let i = anchors.firstIndex(of: current) else {
            selectSyllable(anchor: dir < 0 ? anchors[anchors.count - 1] : anchors[0])
            return
        }
        guard anchors.indices.contains(i + dir) else {
            lastEditMessage = dir > 0 ? "That was the last syllable." : "That is the first syllable."
            return
        }
        selectSyllable(anchor: anchors[i + dir])
    }

    /// After a syllable is committed (spec §5.6): when it is held on past the notes that were
    /// selected for it, the first note after them is selected, ready to become the next
    /// syllable; otherwise the next syllable is.
    func advanceAfterSyllable() {
        guard let model = piece?.model, case .syllable(_, let extent, _, _, _) = syllableTarget else { return }
        let picked = extent.filter(selection.contains)
        if let last = picked.last, let i = extent.firstIndex(of: last), i + 1 < extent.count {
            selection = [extent[i + 1]]
            showNote(extent[i + 1])
            return
        }
        // the first sounding note after the syllable: it starts the next one (or is to)
        let notes = model.syllableNotes(track: editingTrack)
        guard let end = extent.last, let e = notes.firstIndex(where: { $0.uid == end }),
              let next = notes[(e + 1)...].first(where: { !$0.silent }) else {
            lastEditMessage = "That was the last note."
            return
        }
        if model.syllable(track: editingTrack, anchor: next.uid) != nil { selectSyllable(anchor: next.uid) }
        else { selection = [next.uid]; showNote(next.uid) }
    }

    /// Grows (+1) or shrinks (-1) the selected run by one note at its end.
    func extendSyllableRun(by dir: Int) {
        guard let model = piece?.model, case .run(let first, let last, _, _, _, _) = syllableTarget else { return }
        let notes = model.syllableNotes(track: editingTrack)
        guard let a = notes.firstIndex(where: { $0.uid == first }), let b = notes.firstIndex(where: { $0.uid == last }) else { return }
        let nb = b + dir
        guard nb >= a, nb < notes.count else { return }
        selection = Set(notes[a...nb].map(\.uid))
        showNote(notes[nb].uid)
    }

    // MARK: Helpers

    private func runUIDs(from first: String, to last: String, track: Int) -> [String] {
        guard let notes = piece?.model?.syllableNotes(track: track),
              let a = notes.firstIndex(where: { $0.uid == first }), let b = notes.firstIndex(where: { $0.uid == last }) else { return [] }
        return notes[min(a, b)...max(a, b)].map(\.uid)
    }

    private func phrases(of uids: [String], track: Int) -> Set<Int> {
        guard let model = piece?.model else { return [] }
        let idx = uids.compactMap { model.location(ofTrajectory: $0)?.phraseIdx }
        guard let lo = idx.min(), let hi = idx.max() else { return [] }
        return Set(lo...hi)
    }

    /// Scrolls the plot so the note is in view (one jump, no animation).
    private func showNote(_ uid: String) {
        guard let model = piece?.model, let loc = model.location(ofTrajectory: uid) else { return }
        let phrase = model.phraseGrid[loc.track][loc.phraseIdx]
        let row = phrase.trajectoryGrid[loc.stringIdx]
        let t = (phrase.startTime ?? 0) + row[..<loc.trajIdx].reduce(0) { $0 + $1.durTot }
        let margin = viewport.timeSpan * 0.05
        if t < viewport.timeStart + margin || t > viewport.timeEnd - margin { centerViewport(on: t) }
    }
}
