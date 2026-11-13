# HANDOFF — IDTAPCore

Updated: 2026-09-05, twelfth pass (worker `swift-core`, branch `pkg/core`)

## State

M1 reached. `swift build && swift test --filter IDTAPCoreTests`: **182 tests, 0 failures**.
Every idtap-contract fixture file passes (62 files under `fixtures/`: pitch 23, raga 6,
trajectory 19, phrase 2, piece 5, articulation 1, automation 1, chikari 2, group 1, meter 2).
The conformance harness skips with a message when the checkout is absent and hard-fails under
`REQUIRE_CONTRACT=1`. `Sources/IDTAPScore/Score.swift` was **not** modified.

## Public surface

| Type / function | Notes |
|---|---|
| `JSONValue` (`JSON/JSONValue.swift`) | Value tree; `parse(Data)`, `serialized()`. Numbers re-encode with JavaScript `Number::toString` digits (`jsNumberString`). |
| `WireDate`, `WireObjectID` | ISO-8601 / `{"$date"}` / epoch ms in; ISO UTC `Z` with milliseconds out. `{"$oid"}` or string in; string out. |
| `Pitch`, `Raga`, `Trajectory`, `Phrase`, `Piece`, `Meter`, `Pulse`, `PulseStructure`, `Articulation`, `Automation`, `Chikari`, `Group` | Value types; relationships by `uniqueId`. Every one has `fromJSON` / `toJSON` and keeps unknown keys in `extra`. |
| `Piece.fromJSON(_ json: JSONValue, ragaRules: JSONValue? = nil) -> Piece` | The healing loader. `ragaRules` is the `/getRaagRule` response (envelope or bare), grafted into the raga JSON before decoding, as `EditorComponent.vue` does. |
| `piece.toJSON() -> JSONValue` | Canonical stripped form: no `durArray`, `sectionCategorization`, `sectionStarts`, `sectionStartsGrid`, `phrases`, `collections`; phrase `raga` stripped; trajectory `name`/`tags` stripped; chikari `pitches` stripped. |
| `piece.excerptRange: (start: Double, end: Double)?` | Typed view of the `excerptRange` field (raw JSON kept in `excerptRangeJSON` for round-trip). See "Excerpts" below. |
| `ScoreBuilder.build(_ piece: Piece, sampleInterval: Double = 0.005) -> IDTAPScore.Score` | See below. Also public: `ScoreBuilder.meterPulses(_:)`, `.tuningTones(_:)`, `.voice(for:)`, `.vowelIndex(_:)`, `.vowelNames`, `.articulationAmplitudes`. |
| `DisplayDescription.build(_ piece: Piece, minDrawDur: Double = 0.01) -> DisplayDescription` | See below. Also public: `DisplayDescription.sample(_:start:minDrawDur:)`, `.sargamLines(_:)`. |

### ScoreBuilder (port of the scheduling half of `Synths.vue`)

- One `ScoreTrack` per `piece.instrumentation` entry, in order. `instrument` is the synthesised
  voice (`voice(for:)`: sitar/sarangi/vocal M/vocal F themselves; violin, esraj, bansuri,
  shehnai, harmonium → sarangi; the plucked rest → sitar); `instrumentationName` keeps the
  original string.
- Strings: two for sitar and sarangi (`trajectoryGrid[0]` and `[1]`), one otherwise. Each string
  is `piece.allTrajectories(track:stringIdx:)` laid end to end from 0 (`getStarts(durTots)`,
  exactly the web's time base). Zero/NaN-duration trajectories are skipped.
- `id == 12` → `ScoreSegment(silent: true, trajectoryID: 12)`. Otherwise
  `max(2, round(durTot / 5 ms))` points of `compute(x, logScale: true)` (log2 Hz, **no**
  transposition — the engine applies it), point i at `x = i / (count − 1)`.
- `gain`: only for vocal and sarangi voices, only when the trajectory has an automation lane, and
  elided (nil) when the lane is unity. Sampled from `Automation.valueAtX` on the same grid as
  `logFreq` (same count). Range 0…1; the web's Klatt scaled it by 0.125 — that is the engine's
  voice level, not the score's.
- Articulations: `"0.00"`-style keys × `durTot` + segment start; amplitudes pluck 0.5,
  hammer-off 0.5, hammer-on 0.3, slide 0.1, dampen 0 (n/a), consonant 0. Sorted by time. Emitted
  for every non-silent trajectory on every voice (vocal trajectories normally have none).
- `vowel`: vocal voices only; index into `["a","ā","i","ī","u","ū","ē","ai","ō","au","_"]`
  (same order as `idtap_vowel_index` / `vowels.cpp`); nil when absent or unknown.
  `ScoreBuilderTests.testVowelTableMatchesTheEngineOrder` pins the table to `Trajectory.vIsos`;
  the cross-package check against `idtap_vowel_index` belongs in IDTAPAudioTests (todo for the
  integrator, one test).
- `fromSilence` / `toSilence`: first/last on the string, or neighbour `id == 12`
  (Synths.vue:1065-1080 semantics over the whole string).
- Chikari (`ScoreInstrument.sitar` tracks only): `frequencies` = `raga.chikariPitches` non-nil
  in order (Sa₂, Sa₁, Pa₁ if the raga has pa, Ga₁ if exactly one ga variant); `strums` at
  `phrase.startTime + Number(key)` for every `phrase.chikaris` key, mask = all present strings,
  delay 0.01, amplitude 0.5, sorted.
- `meterPulses`: every `lowestLayer == 0` pulse of every meter; `isVibhag` when the running
  matra index mod the cycle length hits a boundary of `hierarchy[0]` (array) or the tala
  preset's; a flat hierarchy yields no vibhags (as the web). Merged and sorted.
- `tuningTones`: `raga.getPitches(low: f, high: 2f)` minus the upper Sa, labelled with
  `sargamLetter`.
- `duration = piece.durTot`.

### DisplayDescription (Core-local twin of `IDTAPCanvas.DisplayPiece`)

Same shape, same field names, so the integrator adapts field by field:

| Core | Canvas |
|---|---|
| `DisplayDescription` {duration, trajectories, sargamLines, markers} | `DisplayPiece` |
| `DisplayDescription.Polyline` {id, track, string, points, trajectoryID, isSilent} | `DisplayTrajectory` |
| `DisplayDescription.Point` {t, lf} | `SIMDPoint` |
| `DisplayDescription.SargamLine` {logFreq, label, rank} | `SargamLine` |
| `DisplayDescription.Marker` {kind, time, logFreq?, text?, layer, position?, trajectoryID?} | `DisplayMarker` (same `Kind` case names; `position` is NEW and Core-only until Canvas adds it) |

- Polylines: `makeTrajData` (TranscriptionLayer.vue:3318) — `max(2, round(durTot / 0.01))`
  points `linSpace`d over `[start, end]`, `lf = compute(x, logScale: true)`. Start times follow
  piece.ts `trajStartTimes`: main string cumulative `durTot` from 0; second string
  `phrase.startTime + traj.startTime` (`DisplayDescription.trajectoryStarts`). Silent
  trajectories are listed with `isSilent: true` and no points. Two strings for sitar/sarangi,
  one otherwise.
- Markers (sorted by time; `layer` = track except meter pulses; `trajectoryID` is set on every
  glyph that belongs to a trajectory — pluck, dampen, hammer/slide, krintin, sargam label, bol,
  vowel, consonant — and nil on structural markers):
  - `phraseDivision` at every `phrase.startTime`; `sectionStart` when `isSectionStart`.
  - **Sitar instrumentation only** (renderTraj draws glyphs only when `inst === Sitar`), both
    strings: `pluck` at the key's time and pitch (`text` = stroke); `dampen` at the trajectory's
    END at `compute(1)` whatever the key (renderDampener); `hammerOn` / `hammerOff` / `slide`
    at the key's time but at the pitch just BEFORE it, `compute(key − 0.01)` (renderKrintin);
    a slide's `text` is `"up"` / `"down"`. `krintin`: one tick per krintin-family trajectory
    (ids 7…10) at its start, `text` = the trajectory name — the web has no glyph for this, it is
    the canvas's affordance.
  - `chikari` at `phrase.startTime + key`, on the main string's curve at that moment, or at
    `log2(fundamental)` during silence (renderChikari).
  - `sargamLabel` (main string, every track; piece.ts `allDisplaySargam`): one per pitch
    boundary of every sounding trajectory (`durArray` starts plus the end), skipping a label
    whose log-frequency equals the previous one's; `text` = `sargamLetter`; `position` 0…5 is
    renderSargam's slot (0 below, 1 above, 2 above-left, 3 below-left, 4 above-right,
    5 below-right) chosen from the neighbours and phrase ends. Solfege / chroma / western
    spellings are available from `Pitch` if the canvas wants a representation toggle.
  - `bol` (main string; `allDisplayBols`): `strokeNickname` ("da"/"ra") of every trajectory
    plucked at `"0.00"`, at its start and first pitch.
  - **Vocal instrumentation**: `consonant` diamonds at the start (`"0.00"` consonant) and end
    (`"1.00"` consonant) of a trajectory, `text` = the consonant's English transliteration
    (a bare letter, as the web's ending-consonant label); `vowel` labels at
    `Phrase.firstTrajIdxs` (first of phrase, after silence, with a starting consonant, after
    an ending consonant, or a vowel change), at the first pitch, `text` = English
    transliteration with the starting consonant folded in ("kā").
  - `meterPulse` for every pulse of every meter with `layer = pulse.lowestLayer`.
- Sargam lines: `raga.getPitches(low: 75, high: 2400)`, `rank` 0 = sa, 1 = pa, 2 = other.

### Excerpts (what the app must do with `piece.excerptRange`)

When it is non-nil the transcription covers only `[start, end]` seconds of the recording, and
**every time in the model, the Score and the DisplayDescription is relative to `start`**
(phrase 0 starts at 0, not at `start`). The web app (EditorComponent.vue:943,
EditorAudioPlayer.vue:1936, MelographLayer.vue:109, XAxis.vue:113):

1. Slices the decoded audio to `[start, end]` before playing it (sample `round(start·sr)` to
   `round(end·sr)`), so the recording's sample 0 is the piece's time 0.
2. Takes the timeline duration as `end − start` instead of the recording's duration.
3. Melograph: keeps only the chunks whose start lies in `[start, end]` and subtracts `start`
   from each chunk's start time.
4. Axis: in "real time" display mode labels show `time + start`; otherwise piece time.
5. Spectrogram: the web's SpectrogramLayer applies **no** offset and `make_spec_data.py` knows
   nothing about excerpts, so the stored spectrogram spans the whole recording. The app should
   slice the spectrogram columns to `[start, end]` the way it slices the melograph; the web
   does not, which is a web bug, not a contract.

`null` on the wire reads as nil and is re-emitted as `null`; setting nil drops the key.

## Performance (`PerformanceTests`, 400 phrases / 3,334 trajectories / 37 min / 6.7 MB JSON)

| Step | debug | release |
|---|---|---|
| `JSONValue.parse` (hand-written UTF-8 scanner) | ~135 ms | ~31 ms (was ~217 ms via `JSONSerialization`) |
| `Piece.fromJSON` | ~55 ms | ~19 ms |
| `ScoreBuilder.build` (456k control points) | ~240 ms | ~25 ms |
| `DisplayDescription.build` (21k markers) | ~150 ms | ~17 ms |
| `toJSON().serialized()` | ~250 ms | ~120 ms |

The test asserts `fromJSON < 1 s` and the two builders `< 2 s` in debug and prints the table;
`testMeasureFromJSON` is the XCTest `measure` baseline. Encoding is now the largest cost (the
JavaScript-compatible number formatting); it only runs on save.

## Editing (M4 foundation, `Sources/IDTAPCore/Edit/`)

Pure model operations, no UI, each a `mutating` method on `Piece` that throws `EditError` and
ends with `settleAfterEdit(track:)` — the invariant pass the web runs after an edit:
`phrase.reset()` on every phrase of the track (durTot/durArray from trajectories, start times,
nums, phraseIdx), `piece.durArrayFromPhrases()`, `ensureStringSynchronization()`,
`updateStartTimes()`; plus dropping zero-length trajectories. It is idempotent.

Trajectories are addressed by `TrajectoryLocation(track, phraseIdx, stringIdx, trajIdx)` —
the index into `trajectoryGrid[stringIdx]`; `piece.location(ofTrajectory: uniqueId)` finds one,
`previousLocation(onSameString:)` / `nextLocation(onSameString:)` walk across phrases.

| Operation | Web source | Notes |
|---|---|---|
| `insertSilentTrajectoryLeft/Right(at:duration:)` | TranscriptionLayer.vue:3941 / 4008 | carves 0.1 s (a tenth of a short trajectory) off the first/last segment; refuses silent trajectories and silent neighbours |
| `insertFixedTrajectoryLeft/Right(at:duration:)` | :4048 / 4115 | fixed on the first/last pitch; pluck and starting consonant move left, ending consonant moves right |
| `deleteTrajectories(at:)` / `deleteTrajectory(at:)` | :3242 | each becomes silence of the same length, then `consolidateSilentTrajs` per phrase |
| `insertPhraseDivision(track:phraseIdx:at:)` → new phrase id | :7108 | snaps to a group's / trajectory's nearer end on the main string, or splits a silence at the exact time on both strings; later chikaris move re-keyed; the second string is redistributed (spanning trajectory split); new phrase is never a section start |
| `deletePhraseDivision(track:phraseIdx:)` | :3155 | merges into the previous phrase (chikaris re-keyed by its duration, strings appended, ad-hoc categories unioned, section metadata dropped), then `consolidateContinuousTrajectories` |
| `dragDotTimes(at:)`, `constrainDragDotTime(at:dot:time:options:)` | :4284 | dots on a phrase division are locked; ≥ `minTrajDur` (10 ms) from a sounding neighbour, free up to a silent one |
| `moveDragDot(at:dot:time:logFreq:options:)` → applied (time, logFreq) | :4541 + :4701 | constrain → sargam magnet or attachment (across a silence within 0.05 log2 and 0.05 s; next to a sounding neighbour within 0.05 log2) → pitch via `raga.pitchFromLogFreq` (fixed/vibrato move both pitches) → durations (inner dot reshapes `durArray`; end dots move the boundary, the neighbour absorbs it; chikaris follow a moved phrase start) → krintin keys → settle |
| `nudgeDragDot(at:dot:_:alted:sargamMagnet:options:)` | :6054 | 10 ms / 0.0025 log2 per step, ×5 alted; magnet steps through `raga.swaraObjects` with octave wrap |
| `nudgeSlope(at:_:)`, `setSlope(at:_:)` | :6035, EditorComponent `alterSlope` | 0.1 log2 steps, clamped to slope 1…8; only ids 2…5 |
| `createGroup(track:phraseIdx:stringIdx:trajIdxs:)`, `addTrajectory(at:toGroup:)` | :3924, group.ts | members sorted by num, must be contiguous; sets `groupId` on members |
| `insertChikari(track:phraseIdx:at:)` → key, `removeChikari(track:phraseIdx:key:)` / `removeChikari(uniqueId:)`, `nudgeChikari(track:phraseIdx:key:by:)` → key, `allDisplayChikaris(track:)` | :7574, :5497, :5921, piece.ts:1176 | keys are phrase-relative seconds rounded to 10 ms in JavaScript spelling (`Piece.chikariKey`) |
| `nudgePhraseDivision(track:phraseIdx:by: ±1)` | :5805 | delete + re-insert one trajectory over, carrying the phrase's categorisation, ad-hoc categories and section status with its categorisation; no-op when it would empty a phrase |
| `retypeTrajectory(at:to:)`, `setVibrato(at:_:)`, `setDampen(at:_:)` | :7878 mutateTraj, EditorComponent alterVibObj / dampenEmit | round-trips the trajectory through its JSON with the new id (same uniqueId); shape defaults re-derived; see divergence 10 |
| `setVowel(at:_:)`, `setStartConsonant(at:_:)`, `setEndConsonant(at:_:)` and `Trajectory.updateVowel / addConsonant / changeConsonant / removeConsonant` | trajectory.ts:854/644/671/622, EditorComponent vowelEmit / start-/endConsonantEmit | nil removes, absent adds, present changes; unknown spellings throw |
| `setSectionStart(track:phraseIdx:_:)`, `sectionIndex(track:phraseIdx:)`, `setSectionTopLevel(track:sectionIdx:_:)`, `setSectionChoice(track:sectionIdx:group:choice:)`, `setAdHocSectionField(track:sectionIdx:index:_:)`, `removeLastAdHocSectionField(track:sectionIdx:)` | TrajSelectPanel updatePhraseDivType, SectionLabelEditor | the three section grids stay index-aligned; a choice is exclusive within its group (`Piece.sectionChoiceGroups`); phrase 0 always starts a section |
| `insertTrajectory(track:points:id:options:)` → location, `TrajectoryPoint`, `NewTrajectoryOptions`, `phraseIdxFromTime(_:track:)` | insertNewTrajDot :6941 + EditorComponent newTrajEmit :1796 | points sorted, ≥ minTrajDur apart, all inside one silence of one phrase (a start exactly at a sounding trajectory's end is allowed); first/last snap to the silence's edges within 0.05 s and take the neighbour's pitch within 0.05 log2; pitches via `pitchFromLogFreq` (sargam magnet zeroes the offset); durArray from the points unless it does not fit the shape (then the shape's default); pluck "da" at 0.00 for plucked voices unless `pluck` is off, dampen at 1.00 on request (never on vocal); the silence is carved around it |
| `copyTrajectories(at:)` → `TrajectoryClipboard`, `pasteTrajectories(_:track:at:stringIdx:)` → locations | ⌘C :5457, pasteTrajs :7757 | the clipboard keeps each trajectory with its offset from the first and its groupId; a paste needs one silence of one phrase to hold the whole span, clones get fresh uniqueIds and are carved in at their offsets (start-together / end-together / split), groups are re-created among the clones; refuses without changing anything otherwise |
| `Trajectory.updateKrintinArticulations()` | :4646 | re-keys hammer/slide articulations to the segment boundaries; run after every duration change on ids 7…11 |
| `Phrase.trajIdxFromTime(_:stringIdx:)`, `consolidateContinuousTrajectories()` | phrase.ts | ported |

`DragDotOptions` carries `minTrajDur`, the two attachment thresholds (the web's time threshold
scales with zoom: 0.05 s at the default zoom) and an optional `sargamMagnetLogFreqs` list.

**Undo by snapshot.** `Piece` is a value type with no reference cycles: `let before = piece`
before any of the operations above and `piece = before` restores it exactly (every
`EditTests` case asserts `piece == reload(piece)` after the edit, and the delete test asserts
the snapshot restore). All operations are safe to undo by value replacement; none holds state
outside the Piece. The only non-determinism is fresh `uniqueId`s for trajectories/phrases an
operation creates, which is what makes the snapshot the right undo primitive (an inverse
operation would mint different ids). A failed operation (throws) leaves the piece unchanged —
validation happens before mutation.

**Consonant tables (known-wrong-but-faithful).** `Trajectory.cIsos/cIpas/cHindis/cEngTrans`
are trajectory.ts:368-380 byte for byte, so three faults carry over on purpose, for parity of
what a document says: (1) the retroflex ṇa / ण / ɳ is missing; (2) 'na' appears twice, at
index 14 (न, IPA n) and 19 (न, IPA n̪), so a "na" consonant always resolves to index 14; (3)
index 21 'pha' is spelled with the nukta फ़ instead of फ. `PhonemeEditTests` pins all three.
Fix them in both implementations at once, never here alone.

### Meter editing (`Sources/IDTAPCore/Model/Meter*.swift`, port of meter.ts 641-2626)

All `mutating` on `Meter`, throwing `MeterError`; pulses are addressed by `uniqueId`. meter.ts
shares one Pulse object between a parent layer and the child structure it heads; here every
structure holds its own copy and `forEachCopy` / `propagate` keep the copies identical, so the
end state is the reference's. The builder now builds one cycle at a time (`Meter.buildCycle`)
and `growCycle` appends one; the golden meter tests are unchanged.

| Operation | meter.ts | Notes |
|---|---|---|
| `PulseStructure.adjustLinearOffsets(_:override:)`, `adjustProportionalOffsets`, `fixOffsets`, `setTempo`, `setStartTime`, `getPulseIdxFromId` | 264-380 | offsets beyond ±½ pulse refused unless `override`; a non-zero first offset re-bases the structure |
| `offsetPulse(_:by:override:)` → `offsetSegmentBoundary` / `offsetPulseDirect` / `replaceAllChildrenPulseStructures` | 1321, 2465, 1330, 1207 | a vibhag boundary re-spaces both neighbouring segments evenly; any other pulse moves within its structure and its subdivisions are rebuilt |
| `resetTempo()` | 1387 | generalised over the layer count (the reference spells out 1–4 layers); no pulse moves |
| `growCycle(s)`, `shrinkCycle(s)`, `growLayer(s)`, `shrinkLayer(s)`, `alterLayer(_:_:)` | 680-895 | |
| `adjustTempo`, `setStartTime`, `adjustStartTime`, `trimEndTime(anchor: .vibhag/.matra)` | 1752-1787, 1877 | trim redistributes the trailing matras and subdivisions, hidden ones included, as the reference does |
| `hidePulseAndPriors`, `hidePulseAndFollowing`, `showPriorPulses`, `showLaterPulses`, `limitPropCorporeality(propStartTime:propEndTime:)` | 658-680, 1808 | `hidePulse…` takes the proportion from the pulse's ABSOLUTE time over the duration, as meter.ts does — only right for a meter starting at 0 (web bug, kept) |
| `addTimePoints(_:layer:)`, `Meter.fromTimePoints(_:hierarchy:repetitions:layer:talaName:)`, `findClosestIdxs` | 918, 1022, 2614 | tapped-time construction; `layer: 1` taps subdivisions |
| `getMusicalTime(_:referenceLevel:)` → `MusicalTime?`, `pulseIndexToHierarchicalPosition`, `hierarchicalPositionToPulseIndex` | 2284 | nil outside the meter |
| `getMatraPulses`, `getSegmentBoundaryIndices`, `isSegmentBoundary`, `getSegmentForMatraIndex`, `getPSFromId`, `getPulseFromId`, `cycleOfPulse`, `getHierarchyMult` | 2380-2460 | |
| `Piece.addMeter(_:)` (overlap check, 100 ms tolerance), `removeMeter(id:)`, `updateMeter(_:)`, `meterMagnetize(_:)`, `adjacentMeterPulse(_:_:)` | piece.ts 600, TranscriptionLayer.vue 6885 | the magnet is what the drag-dot nudge uses in meter-magnet mode |

Tests port meter.test.ts (segment helpers, segment offsets, offset serialization, addTimePoints)
and add one per operation; every test reloads the meter and checks pulse times, layers,
byte-stability and that all copies of a shared pulse agree.

## Analysis (`Sources/IDTAPCore/Analysis/`, port of src/js/query.ts and src/js/analysis.ts)

Pure functions over a Piece; nothing fetches (the reference's `instantiatePiece` / `Query.single`
that load from the server are not ported — build the Piece first, then query it).

| API | Source | Notes |
|---|---|---|
| `Trajectory.durationsOfFixedPitches(outputType:)`, `fixedPitchDurations(of:outputType:countType:)`, `Piece.durationsOfFixedPitches(track:stringIdx:outputType:)`, `Piece.proportionsOfFixedPitches(track:outputType:)`, `Piece.allPitchNumbers(track:repetition:)`, `Pitch.octavedScaleDegree` | trajectory.ts:699, piece.ts:76/1298/842 | results are `[String: Double]` keyed by the spelling of `PitchOutputType` (pitchNumber, chroma, scaleDegree, sargamLetter, octavedSargamLetter, octavedScaleDegree), as JavaScript keys them |
| `Analysis.pitchTimes`, `condensedDurations`, `durationsOfPitchOnsets`, `segmentByDuration`, `patternCounter`, `argSort`, `chromaSeqToCondensedPitchNums` | analysis.ts | pitches are `PitchValue` (.silence / .number / .string) |
| `Query(piece:options:)` with `QueryOptions`, `QueryCategory` (20 cases), `QueryDesignator`, `QuerySegmentation`, `QueryIdentifier`, `QueryAnswer`; `query.trajectories / identifiers / stringifiedIdentifiers / startTimes / queryAnswers / sectionIndex(ofPhrase:)`; `Query.multiple(piece:queries:segmentation:sequenceLength:minDur:maxDur:every:instrumentIdx:) → MultipleResult`; `findSequenceIndexes`, `testLooseSequenceIndexes` | query.ts | validation throws `QueryError` with the reference's messages; groups are read from `groupsGrid[instrumentIdx]` as the reference does; the query always runs with repetition off (the reference never turns it on) |

Divergences (13): `PitchTimes` advances to a trajectory's end after its last pitch (the
reference does not, which only works for the web's two-pitch fixed trajectories);
`durationsOfPitchOnsets` returns for both count types (the reference returns only for
`proportional`); re-keying fixed-pitch durations to chroma / degree / letter sums pitch numbers
that share a key (the reference overwrites); `connectedSequenceOfTrajectories` records matches
for every category (the reference's push sits inside the `trajSequenceLoose` branch only).
Kept as in the reference: `patternCounter` never counts the first window; consonant queries
have no `endsWith`; a strict trajectory-sequence `startsWith`/`endsWith` tests the first found
occurrence. `NoteViewPhrase` is not needed by any query and stays unported.

### Phrase categorisation, assemblages, sections (ninth pass)

| API | Source | Notes |
|---|---|---|
| `PhraseCategoryGroup` (Phrase, Elaboration, Vocal Articulation, Instrumental Articulation, Incidental; `.keys` in the reference's order), `Phrase.phraseCategory(_:_:)`, `activePhraseCategories(_:)`, `setPhraseCategory(_:_:_:)`, `clearPhraseCategories(_:)`, `setAdHocCategory(index:_:)`, `addAdHocCategory`, `removeLastAdHocCategory`; `Piece.setPhraseCategory(track:phraseIdx:_:_:_:)`, `clearPhraseCategories`, `setAdHocPhraseCategory`, `removeLastAdHocPhraseCategory` | PhraseLabelEditor.vue, shared/types.ts PhraseCatType | checkboxes are independent (multi-select) on `categorizationGrid[0]`; unknown keys throw; a legacy categorisation lacking a group is healed on write |
| `Assemblage` {instrument, name, id, phraseIDs, strands: [Strand{label, phraseIDs, id}]} with `addStrand`, `removeStrand`, `renameStrand`, `addPhrase(_:strandId:)`, `removePhrase`, `movePhraseToStrand`, `loosePhraseIDs`, `loosePhrases(in:)`, `phrases(ofStrand:in:)`, `descriptor` / `descriptor(in:)`, `Assemblage.fromDescriptor(_:phrases:)`; `Piece.assemblages()`, `assemblage(id:)`, `createAssemblage(track:name:)` → id, `deleteAssemblage(id:)`, `renameAssemblage`, `addStrand(toAssemblage:label:)` → id, `removeStrand(fromAssemblage:strandId:)`, `renameStrand`, `addPhrase(toAssemblage:phraseId:strandId:)`, `removePhrase(fromAssemblage:phraseId:)`, `movePhrase(inAssemblage:phraseId:toStrand:)`, `updateAssemblage(_:)` | assemblage.ts, AssemblageEditor.vue | the Piece stores only `assemblageDescriptors` (JSON, as the wire); every Piece-level op loads → mutates → writes the descriptor back with loose ids in start-time order, so they round-trip. Errors carry the reference's messages. `assemblages()` throws on a descriptor naming a phrase that no longer exists (as the reference's getter does) |
| `Section` {phrases, categorization, adHocCategorization} with `allPitches(repetition:)`, `trajectories`; `Piece.sectionsGrid`, `sections`; `NoteViewPhrase`, `Phrase.toNoteViewPhrase()` | section.ts, piece.ts:734, noteViewPhrase.ts, phrase.ts toNoteViewPhrase | |

Divergence 14: the reference's Backspace removal of a phrase from an assemblage does not
write the descriptor back (the change is lost on save); `removePhrase(fromAssemblage:)` does.

### Raga and tuning editing (tenth pass; EditorAudioPlayer.vue tuning panel, EditorComponent updateSaFreq)

| API | Notes |
|---|---|
| `Raga.hasRule(swara:lowered:)`, `setRule(swara:lowered:present:)` | toggles a variant (sa/pa are single-valued: omit `lowered`); the flat `ratios` are regenerated from `tuning` so the count always matches the rule set and every other degree keeps its tuning |
| `Raga.equalTemperedRatios`, `setRatio(at:_:)`, `setCentsDeviation(at:cents:)`, `centsDeviation(at:)`, `resetTunings()`, `regenerateRatiosFromTuning()` | the panel's slider is a deviation in cents from the equal-tempered degree; `setRatio` writes both `ratios[i]` and the matching `tuning` entry (`updateTuning`) |
| `Phrase.realignPitches()`, `Piece.realignPitches()` | every pitch takes the raga's current `stratifiedRatios` (`instantiateTuning`) |
| `Piece.setSaFrequency(_:)` (= `updateFundamental`), `setRagaRule(swara:lowered:present:)`, `setRagaCentsDeviation(at:cents:)`, `setRagaRatio(at:_:)`, `resetRagaTunings()` | the Piece forms realign every pitch afterwards; `chikariPitches`, sargam lines and tuning tones follow the raga automatically |

The `updateFundamental` chain is the web's: `pitch.fundamental` changes, ratio/oct/offset stay,
so every frequency scales by the ratio of fundamentals; a reload reproduces the frequencies
exactly because `ratios` and `tuning` are on the wire (PROP-1). Divergence 15: the reference
regenerates ratios from equal temperament only at construction and otherwise leaves them
misaligned after a rule change (the count-mismatch guard then serves `tuning`); regenerating
from `tuning` yields the same frequencies with aligned ratios.

### Incremental display (tenth pass)

`DisplayDescription.update(_ previous:for:track:changedPhrases:)` rebuilds only the named
phrases (plus any phrase of that track whose start time moved, and the whole track when its
phrase count changed), the track's label pass (sargam labels, bols, chikaris: no sampling) and
the meter pulses; `update(_:for:changedTracks:)` is the coarse form. To support it, `Polyline`
gained `phraseIdx`, `Marker` gained `phraseIdx?` (nil for track-level labels and meter pulses)
and the description records `phraseStarts` per track — all additive with defaults. Every test
checks the update equals a full rebuild. On the 37-minute synthetic piece (400 phrases,
one phrase edited):

| | full build | incremental update |
|---|---|---|
| debug | 142 ms | 25 ms |
| release | 16 ms | 3 ms |

### Second string, differences, validation (eleventh pass)

- **Second string.** Every editing operation takes its string from the `TrajectoryLocation`
  (or `NewTrajectoryOptions.stringIdx` / `pasteTrajectories(stringIdx:)`) and already follows
  the web's second-string mode: its own silence, its own neighbours (`previousLocation` /
  `nextLocation(onSameString:)`), division locks per string, phrase divisions cutting it
  (`nudgeSecondString`), and `settleAfterEdit`'s string sync keeping it spanning the phrase.
  `SecondStringEditTests` pins insert, delete, drag, nudge, draw, phrase division, copy/paste
  and retype on `stringIdx: 1`. Groups stay main-string only, as in the web.
- `Piece.summaryOfDifferences(from other:) -> [String]`: human-readable lines, coarse to fine —
  document fields, raga (name, fundamental, rule set with the letters, tuning), duration,
  meters matched by id (added / removed / start, tempo, cycles, hierarchy, pulses moved,
  visible range), per track phrase counts and phrases matched by uniqueId (added / removed /
  moved / duration / trajectories per string / chikaris / groups / categorisation / section
  start), section categorisations, assemblages. Empty for a reload of the same piece. For the
  save-conflict warning: `server.summaryOfDifferences(from: baseline)` says what moved under
  you, `mine.summaryOfDifferences(from: baseline)` what you changed.
- `Piece.validate() -> [String]`, `isValid`: the invariants the loader and builders rely on —
  grids sized to the instrumentation; phrase start/durTot/pieceIdx against the main string;
  phrase and track durArrays summing to 1; polyphonic second string spanning the phrase;
  trajectory durTot > 0, num/phraseIdx/startTime, pitches present, durArray summing to 1 with
  the shape's segment count (multi-bend, slide and vibrato excepted), finite frequencies,
  numeric articulation keys, groupId naming a group; unique phrase / trajectory / chikari ids;
  groups with ≥ 2 adjacent members on the main string whose nums match; first phrase a section
  start and section categorisations counted against the section starts; meters sound and
  non-overlapping (the `addMeter` rule); assemblages naming existing phrases. `settleAfterEdit`
  repairs the timing class; identity problems (duplicate ids) it cannot. Note the contract
  fixtures reuse ids on purpose and report exactly that class.

### Contract proposals and the extractor (twelfth pass)

- **`Fixtures/contract-proposals/`** (see its README and `PROPOSALS-entry.md`, the PROP-5
  text to carry to idtap-contract): eight `edit/` fixtures (piece before, operation in the
  web's vocabulary, observables after — durations, phrase starts, per-string shapes,
  durArrays, pitch frequencies, articulations, surviving ids) for delete, silent/fixed insert,
  phrase division inside a silence and snapped to a trajectory end, division deletion, inner
  and end drag dots; two `raga/` fixtures for the RAGA-2 rule-set/ratios count mismatch (more
  rules than ratios, fewer). `ContractProposalTests` regenerates them with
  `IDTAP_WRITE_PROPOSALS=1` and otherwise checks they are current and that every edit fixture
  replays from its JSON to its expected block. `JSONValue.serialized(pretty:)` was added for
  the files.
- **Extractor** (server/extract.ts `DN_Extractor`, row construction only, no workbook):
  `Extractor(piece:options:)` with `ExtractOptions{segmentation: .userDefined/.silence/
  .chikari/.melodicDiscontinuity, pitchRepresentation, endSequenceLength = 3, track}`;
  `segments`, `segmentOutputs` (pitch sequences: silences dropped, repeats only when
  re-articulated), `allEnds`, `uniqueEnds` (most frequent first), `uniqueEndsDict`,
  `backPropagatedFromEndsPitchSubSegments`, `evenlyInserted…`; the five sheets of
  `createWorkbook` as `ExcelSheet{title, rows: [[ExcelCell]]}` (rows 1–6 boilerplate, row 7
  header, data from row 8, columns A–B blank, C–E segment/start/end as `displayTime`);
  `Piece.excelRows(options:)` and `Piece.jsonExport(options:)` (`{segmentation,
  pitchRepresentation, endSequenceLength, segments, sheets}`). The scale-degree
  representations refuse a raga with two variants of one swara, as the reference does; chikari
  segmentation is sitar-only and, as in the reference, raises when segments are computed.
  Note for the integrator: the request called this a "per-trajectory row" export; extract.ts is
  the ending-sequences spreadsheet, and that is what was ported.

### Syllable tier, system, phoneme packs (contract 0.3.0: PROP-7, PROP-8, PROP-9)

`Sources/IDTAPCore/Syllables/`. The model layer only: there is no syllable or lyrics UI,
because it has not been designed yet. Each rule ports the function of the same name in
idtap-contract `conformance/syllables.py`. `ContractSyllableTests` runs every
`fixtures/syllable` and `fixtures/system` fixture. The rehome fixtures are run twice: once
through the reference `rehome(before, after)`, and once through this port's own split and
merge code. `SyllableTierTests` covers behaviour the fixtures don't.

- **Wire**: `Piece.system` (`TranscriptionSystem`, kept verbatim), `Piece.lyricsTextJSON` /
  `lyricsText`, `Phrase.syllables: [Syllable]?` (nil = key absent = not healed yet). A
  `Syllable` *is* its JSON object; the typed properties read and write it. So unknown keys,
  odd types, a missing `t` and so on round-trip exactly. A `syllables` value that is not a
  list of objects is kept verbatim in `extra`.
- **Flag** = `piece.system` present (`syllableTierEnabled`). On: the loader persists the heal.
  Off: stored syllables are preserved byte-identical, a phrase without the key leaves without
  it, and its legacy fields are written as they always were. Heal-for-reads is
  `effectiveSyllables(track:)`.
- **Projection (dual-write)**: in every phrase that carries the tier, the legacy fields are
  its projection, both in memory and on the wire. The loader projects; `settleAfterEdit`
  re-projects; `toJSON` projects a copy. Only hindi-urdu projects anything (its `legacy`
  blocks); the other packs, and a pack this build doesn't bundle, project nothing. Spans are
  read from the STORED syllables only, as the reference `spans` does; a phrase without the key
  adds no anchors.
- **Load report** (`piece.loadReport`, not part of equality): the invariant errors and warnings,
  plus the write guard, for the document *as it arrived*. `traj-uid-missing` is read from the
  raw JSON, because the model gives every trajectory an id. `checkSyllableInvariants()` and
  `legacySafe()` evaluate the model as it is now. Tier codes **never block a save** in 0.3.0
  (the contract leaves it to the client). `validate()`, the app's save gate, ignores them, and
  `syllableTierWarnings()` lists them for the save message.
- **Edits**: `settleAfterEdit` runs `settleSyllables`, which does four things:
  - re-homes each syllable to the phrase now holding its anchor;
  - drops syllables whose anchor was deleted or became a silence;
  - repairs every unanchored start;
  - re-projects, then records which syllable covers each trajectory (`syllableCoverage`).

  Whether to repair is decided from the tier as it was *before* the edit, or from the track's
  phonetic data now, so deleting the track's only anchor doesn't wipe the track. On hindi-urdu
  the repair heals the run from its legacy fields (they are the projection, so this reads what
  the legacy model would). On other packs, whose legacy fields are empty by design, it
  continues the syllable that covered the run before the edit: nucleus, lyric and tone, plus
  the coda when that syllable is gone.

  Drawn and pasted trajectories go through `adoptNewTrajectories`. Wherever `firstTrajIdxs`
  over the previous trajectory and the new run starts a syllable, one is anchored, healed from
  the new trajectories' own fields, so a trajectory drawn onto the end of another keeps the
  panel's phonemes.

  A merge pools both lists. A side without the key brings its in-memory heal, so its text
  survives being projected. A split gives the new phrase the key. A phrase whose `syllables`
  is unreadable (null, or not a list; `hasUnreadableSyllables`) is off-limits: never healed,
  filled, re-homed into or projected. It reports `syllable-malformed` as the reference does: once
  for a value that is not a list (null is absent and not reported), and once per entry that is
  not an object, has no non-empty string `anchor.traj`, or has a `lyric` that is not an object.
- **Vocal plucks: DIVERGENCES ART-1, open** (to be decided before Swift saves to production).
  Swift's loader removes plucks on vocal trajectories (the ported `vox` rule). TS keeps them
  and adds `strokeNickname`. The projection agrees in both: a tier consonant replaces whatever
  is at `'0.00'`/`'1.00'`. The `project-articulation-overwrite` adapter checks only the keys
  the tier writes.
  `insertFixedTrajectoryLeft` moves the anchor to the new front trajectory,
  `splitIntoSeparateBends` keeps the original id on the first part. The vowel and consonant editors go through the tier on a phrase that
  carries it, keeping their legacy meaning (cut the syllable around the edited trajectory).
  They are offered only on hindi-urdu pieces (`legacyPhonemeEditorsAvailable`; Jon,
  2026-11-13). The app's context menu hides them elsewhere and the model throws. The syllable
  editor is to be the entry method for every tradition; on Hindi pieces the legacy editors
  retire once it ships.
  **PROVISIONAL** (not settled by the contract; the syllable-UI design may change it): how the
  legacy editors map onto the tier, and the repair of unanchored starts.
- **Unbundled phonology** (PROVISIONAL, pending Jon): it is never healed (not even for reads)
  and never gains syllables. A stored tier is kept verbatim. It projects nothing, and its
  guard reason is `pack`.
- **Packs**: `Packs/*.json` are the contract's files byte for byte (a test enforces this), and
  they are bundled as a resource (`PhonemePack.bundled`). No table is copied into code.
  0.3.1: `packVersion` is exposed (hindi-urdu 1.1.0, jyutping 0.2.0, kurmanji 0.2.0), and
  `hint(_:_:)` decodes the display-only "sounds like" hints (`PhonemeHint`; status `proposed`
  until a speaker reviews it). There is no UI for hints yet. Pack keys are NFC; Swift's String
  equality is canonical, so a stored key in another form still resolves, and it is written
  back as stored. The guard answers `(false, ["unreadable"])` for any `syllable-malformed`.
  `deriveIPA` and `derivedTone` (the Jyutping nine-tone count) are computed from them.
- **Vocal tracks only** (contract PR #8, Jon 2026-11-13): `isVocalTrack(k)` is true only for a
  stored label of `Vocal (M)` or `Vocal (F)`; an empty or missing label is not vocal. On any
  other track nothing is healed or created, not even for reads (`healedSyllables` gives nil).
  The legacy fields stay exactly as stored (never projected), and the legacy editors edit
  them directly. A stored tier there is kept and re-homed, but never repaired or projected;
  it is warned about (`track-not-vocal`) and makes the guard give `boundary`.
- **Tracks beyond the instrumentation list** (`unmodelledTracks`, plus their `durArrayGrid`
  rows) are kept verbatim and written back after the modelled tracks. Before this, the loader
  dropped them. They are not drawn, played, healed or projected.
  **DIVERGENCE (deliberate) from TS**, which still truncates them: a piece like that, edited
  in both apps, round-trips differently. No production piece has fewer labels than tracks.
  Aligning TS is being raised with Jon separately (contract-syllables, 2026-11-13).
- **Instrumentation labels** are kept as stored, so an unknown label is no longer written back
  as "Sitar" (it is still *modelled* as a sitar).

**Not ported (M4 later):** the selection model (app-side by decision).

## Ported / stubbed / not ported

- **Ported with reference-checked values:** Pitch (all), Raga (`stratifiedRatios` with the
  count-mismatch guard, `getPitches`, `getFrequencies` derived from it, `pitchFromLogFreq`,
  `chikariPitches`, sargam helpers, `graftRuleSet`), Trajectory (13 shapes bit-for-bit against
  goldens dumped from `trajectory.ts`, default durArrays, implied articulations, consonant /
  vowel transliterations), Phrase (timing, reset, `consolidateSilentTrajs`, `allPitches`,
  grids), Piece (constructor, the whole `fromJSON` healing order, `toJSON`, string sync,
  duration helpers, `allTrajectories`, `allPitches`, `chikariFreqs`), Meter (load, construction
  from hierarchy or tala preset, `allPulses`, `allCorporealPulses`, `realTimes`, `lowestLayer`,
  `cycleDur`, `durTot`, `getPulsesPerCycle`, round-trip; goldens from `meter.ts`).
- **Decode/encode only (opaque JSON):** `assemblageDescriptors`, `excerptRange`,
  `sectionCatGrid` / `adHocSectionCatGrid` contents (healed by `cleanUpSectionCategorization`
  but otherwise carried as `JSONValue`), phrase `categorizationGrid`.
- **Not ported (by brief):** `NoteViewPhrase`, `Assemblage` behaviour, `Section` objects,
  Meter editing operations (grow/offset/tempo/trim — M4), analysis/query helpers
  (`trajFromTime`, `sections`, `durationsOfFixedPitches`, display-vowel helpers…).

## Known divergences from the TypeScript reference (all deliberate, all commented inline)

1. **String-sync uniqueId** (`Piece.ensureStringSynchronization`): when the second string is
   empty or all-silent, `piece.ts` replaces it with a NEW silent trajectory (fresh uniqueId) on
   every load; here an existing single silent trajectory that already spans the phrase is left
   alone, and a replacement reuses the first existing uniqueId. This is what makes
   `decode → encode → decode` byte-stable.
2. **NaN heal** (`Piece.durArrayFromPhrases`): after dropping NaN-duration trajectories the
   piece total is recomputed; the reference leaves `piece.durTot` NaN until the next call.
3. **Dates** are rounded to milliseconds at `Piece` construction (JS precision) so a model equals
   itself after one wire trip.
4. **`Phrase` durArray/durTot comparison** is by value within 1e-9 relative (the reference
   compares array identity, so it always rescales, by a ratio a few ULPs off 1, which is why a
   web re-save is not byte-stable). Same result on real data; here a re-save is byte-exact. The one
   contract fixture with a non-proportional `durArray` (`legacy-embedded-raga-fallback`,
   `[1, 1]` against `durTot 2`) rescales on every decode in BOTH implementations; the round-trip
   test pins the reference's one-decode result for it instead of stability.
5. **`sectionCatGrid` row growth**: `piece.ts` appends one row per extra instrument even when a
   full grid was given (a two-track piece re-saves with three rows). Preserved on purpose so a
   re-save writes what the web would write.
6. **Group** holds member `uniqueId`s and the JSON `num`s instead of trajectory copies;
   `toJSON(resolving:)` writes the members back in full from the phrase.
7. **`pitchFromLogFreq`** takes swara/oct/raised from the quantised pitch itself (idtap#26);
   `getFrequencies` is derived from `getPitches` (idtap#25). Both are the fixed behaviour, not
   the historical one.
8. **`consolidateSilentTrajs`** keeps a silence's articulations and `groupId`; the reference
   rebuilds it from a stripped instrumentation, so a vocal silence gains a sitar pluck and a
   grouped silence leaves its group on reload. `Piece.fromJSON` threads the track's Instrument
   into every trajectory (context wins, the legacy embedded string is the fallback) so a
   reloaded Piece equals the in-memory one.
9. **Editing**: krintin articulations are re-keyed after every duration change, not only
   after a drag; a drag-dot attachment applies both the attached pitch and the attached time
   (the web's release applies the pitch but the un-attached time; its nudge applies both) —
   but only for a dot that is the trajectory's real start or end, and never past the
   constraints, so a locked division dot stays and the krintin family's inner "last pitch" dot
   cannot be pushed past the end into a negative segment (the web's nudge can); the piece's
   very first dot is locked (the web faults there and moves nothing); a single-pitch fixed
   trajectory re-pitches from either dot (the web needs two stored pitches) and its end dot
   snaps like the web's second pitch; neighbours in another phrase attract only for the
   polyphonic instruments, as the web's lookup does; the sargam-magnet nudge up from a pitch
   outside the raga lands on the first degree an octave up (web index −1), down throws (web
   faults); the second-string split reads the pitches before truncating them (the web's inline
   copy in insertNewPhraseDiv did not; its `handleString2TrajectoryNudging` does) and splits
   exactly where the web moves the whole trajectory when the other part is ≤ 1 ms (so a
   phrase's two strings always sum alike; a sub-ms sliver can result); the head of a split
   second-string trajectory takes the shape's default `durArray` (the web keeps the old one,
   now the wrong length); zero-length trajectories are dropped on settle.
9b. **Groups across phrase divisions**: a division cut through a group dissolves it, a group
   beyond the division moves to the new phrase with re-based nums, a merge carries the absorbed
   phrase's groups along, and every settle repairs the groups (nums re-read from the members'
   positions, vanished members dropped, groups with fewer than two or non-adjacent members
   removed, dangling `groupId`s cleared). The web keeps stale references and either writes a
   document its own `Group` constructor rejects on the next load, or crashes on the next
   phrase-division click.
10. **Re-typing** (`retypeTrajectory`): the web keeps the old `durArray` whatever the new
    shape (a bend re-typed as a krintin gets one segment and no hammer); here a `durArray`
    whose length does not fit the new shape yields to the shape's defaults, a re-type to
    silence drops the pitches and merges with an adjacent silence (the loader would do both on
    the next reload anyway). `changeConsonant` without an existing consonant articulation acts
    as `addConsonant` (the web faults). Section choices clear the other keys of their group on
    the piece's grid too (the web clears them on its Section copy only).
12. **Meters**: (a) the wire carries each pulse's `corporeal` flag but not the limits, and
    meter.ts resets the visible range to the whole meter on load, so hidden pulses reappear
    after a save; the loader takes the range from the flags instead. (b) `pulseDur` is always
    `60 / tempo` after an edit (the reference stores a division result one ULP away, which a
    reload then differs from). (c) `trimEndTime` stores each layer's own tempo (the reference
    stores the matra tempo on every layer with a contradicting pulse duration). (d) after
    `trimEndTime`, `resetTempo`, `growCycle`, `shrinkCycle` the corporeal flags are re-applied
    from the limits (the reference leaves them stale until the next limit call).
11. **Drawing a trajectory** (`insertTrajectory`): a point-derived `durArray` that does not fit
    the shape (two clicks for a krintin) yields to the shape's default; the web keeps the
    single segment. Pasting re-creates a group only when the clones stay adjacent (the web's
    `new Group` would throw).
13. **Tracks beyond the instrumentation list** (`Piece.fromJSON`, `unmodelledTracks`): `piece.ts`
   truncates `phraseGrid` to `instrumentation.length`; here the extra tracks (and their
   `durArrayGrid` rows) are kept verbatim and written back, unmodelled. A piece like that,
   edited in both apps, round-trips differently. No production piece has one (2026-11-13).

## Test data

- Contract: `IDTAP_CONTRACT_DIR` (default `~/Documents/2026/MIT/projects/idtap/idtap-contract`).
- Real transcriptions: `RealTranscriptionTests` reads `IDTAP_FIXTURES/transcriptions/*.json`
  and `ragas/<name>.json` (default `~/Documents/2026/MIT/projects/idtap/idtap-fixtures`), decodes,
  grafts, builds Score + DisplayDescription, prints counts and decode time, and asserts a
  byte-stable round trip. **Not yet run** — the pull needs Jon's shell. The under-a-second
  decode budget for a 30-minute piece is unverified until then.

## Next steps

1. Integrator: carry `Marker.position` into `DisplayMarker` (a new optional field on the
   Canvas side) so sargam labels can be placed as the web places them.
2. Jon: `bash scripts/pull-fixtures.sh`, then `swift test --filter RealTranscriptionTests` and
   read the printed counts/timings; fix anything the real documents surface.
3. M4: Meter editing operations, `Section`, `NoteViewPhrase`, editor queries.
