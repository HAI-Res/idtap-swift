# Review: Apps/IDTAP/Document against IDTAPCore (swift-core, 2026-09-05 12:30)

Sixteen findings from a read-only review of DocumentSession.swift, PieceProvider.swift,
DemoPiece.swift and MediaLoaders.swift. None fixed yet (Jon paused the work). Line numbers
are against main 89600a7.

## Bugs (fix first)

1. `currentSectionIdx` uses `Piece.sectionIndex(track:phraseIdx:)`, which answers only when the
   phrase IS a section start; inside a section the labels panel silently does nothing. Use the
   containing section (`sectionStartsGridComputed[track].lastIndex { phraseIdx >= $0 } ?? 0`).
2. "Change Type" menu excludes index 11 (Slide, legal) instead of 12 (Silent).
3. Save conflict summary diffs the server copy against my EDITED model; keep the model as
   loaded and report `server.summaryOfDifferences(from: loadedModel)`.
4. The server copy in the conflict check is decoded without `ragaRules:`; spurious raga lines.
5. `dateModified` after save is parsed with a bare ISO8601DateFormatter (rejects fractional
   seconds) and falls back to the local clock; use `WireDate.parse(string:)`.
10. Marker clicks and marker context menus act on `editingTrack`; the marker's track is
    `marker.layer` for phraseDivision/sectionStart/chikari/label kinds.
11. `removeChikari(near:)` same addressing problem.

## Correctness/robustness

6. `model.dateModified` never updated after a save.
7. `restoreDraft` skips the rules graft and never checks the draft is newer than the server.
13. `applyEdit` never validates; a DEBUG assert on `model.validate()` would catch op bugs early.

## Simplifications (Core already has it)

8. `phraseIndex(at:track:)` re-derives `Piece.phraseIdxFromTime` (returns -1, not nil).
9. Three "phrase whose start is within 0.05 s" searches; carry `Marker.phraseIdx` through the
   adapter instead (PieceProvider drops it and `Polyline.phraseIdx`).
12. Every edit/undo/redo rebuilds ScoreBuilder + DisplayDescription; store the description and
    use `DisplayDescription.update(prev, for:, track:, changedPhrases:)` (17 ms → 3 ms release).
14. `dragHandles` re-derives dot pitches next to `dragDotTimes` (correct; a Core helper later).
15. `phraseStarts` rebuilt from canvas markers; use `model.durStarts(track:)`.
16. DemoPiece hand-builds Score/DisplayPiece with `model: nil`, so the demo is uneditable;
    build a small Core Piece instead.

Confirmed correct: absolute-time `insertPhraseDivision/insertChikari(at:)`, `offsetPulse` delta,
meter signatures, `deletePhraseDivision` semantics, draft healing, validate-before-save,
excerpt handling.
