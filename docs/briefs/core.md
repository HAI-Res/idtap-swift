# Brief: IDTAPCore (fleet session `swift-core`, branch `pkg/core`)

You own `Sources/IDTAPCore` and `Tests/IDTAPCoreTests` in the worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/core`. Read `PLAN.md` first. Do not edit any
other package. You may add to `Sources/IDTAPScore/Score.swift` (fields with defaults only) and
must say so in your HANDOFF.

## Goal

Port the IDTAP domain model from TypeScript to Swift so that (1) every idtap-contract fixture
passes, (2) real transcription documents round-trip, and (3) a `Piece` compiles into a
`Score` (IDTAPScore) and a `DisplayPiece` description for the canvas.

## Reference (read-only)

- `~/Documents/2026/idtap_project/idtap-platform/src/ts/model/*.ts` — the canonical model:
  `pitch.ts` (507), `trajectory.ts` (923), `phrase.ts` (734), `piece.ts` (1511), `raga.ts`
  (513), `group.ts`, `section.ts`, `articulation.ts`, `automation.ts`, `assemblage.ts`,
  `chikari.ts`, `noteViewPhrase.ts`.
- `~/Documents/2026/idtap_project/idtap-platform/src/js/meter.ts` (2629) — Meter, Pulse,
  PulseStructure. Port loading + read-only queries first (see scope).
- `~/Documents/2026/idtap_project/idtap-platform/shared/types.ts`, `shared/enums.ts`.
- `~/Documents/2026/idtap_project/idtap-platform/src/ts/tests/*.test.ts` — 23 vitest files;
  port the assertions that exercise model behaviour.
- `~/Documents/2026/idtap_project/idtap-contract/` — README (read it), `schemas/`,
  `fixtures/<entity>/*.json` (72 fixtures), `conformance/README.md`, `DIVERGENCES.md`,
  `PROPOSALS.md`. The TS adapter is
  `idtap-platform/src/ts/tests/contract-conformance.test.ts` — mirror it in XCTest.

## Design decisions (already made)

- **Value types with IDs.** `struct Pitch`, `struct Trajectory`, `struct Phrase`,
  `struct Piece`, `struct Raga`, `struct Meter`… Relationships by `uniqueId` strings as in the
  JSON. `Group.trajectories` becomes `[String]` of trajectory uniqueIds resolved through the
  phrase. This is what makes undo a snapshot later; do not introduce reference cycles.
- **Decoding by hand**, not synthesized Codable: the wire has three scenarios (stripped /
  legacy-embedded / mixed) and context threading (`ratios`, `fundamental` from the piece's raga
  down to every Pitch: context wins, embedded is fallback). Use a small `JSONValue`
  enum or `[String: Any]` + helpers; whichever you pick, keep unknown keys so `toJSON` can
  round-trip fields we do not model yet (store them in an `extra: [String: JSONValue]`).
- **Dates**: accept ISO-8601 strings and legacy `{"$date": ...}`; emit ISO-8601 UTC with `Z`.
  Accept `{"$oid": ...}` for `_id` (mongoexport fixtures) and plain strings (API).
- **Numbers**: the TS emits integers as `0` not `0.0`; Python emits floats. Encode what the
  contract schema says; fixtures are the arbiter.
- **Piece.fromJSON healing** (port exactly, in this order, from `piece.ts` `fromJSON`):
  raga first → `stratifiedRatios` + `fundamental` as context → `phrases` → `phraseGrid`
  migration → `sectionStartsGrid` → `isSectionStart` migration → meters → reconnect groups →
  "slide at 0.00 becomes pluck" → `consolidateSilentTrajs` → `durArrayFromPhrases` →
  `ensureStringSynchronization` (piece.ts:395-466, idempotent, preserves existing uniqueIds).
- **Raga**: `stratifiedRatios` with the count-mismatch guard (raga.ts:315-358); `getPitches`,
  `pitchFromLogFreq` (uses the quantised pitch's own swara/oct/raised, see idtap#26),
  `getFrequencies` derived from `getPitches` (idtap#25), `chikariPitches`, `sargamLetters`,
  `ruleSetNumPitches`, `setRatios`, `pitchNumberToSargamLetter`, `getPitchNumbers`. Rule-set
  grafting (`ruleSet` from `/getRaagRule`) happens BEFORE `Piece.fromJSON`, exactly as
  EditorComponent.vue:~1000 does; expose `Piece.fromJSON(data, ragaRules: Data?)`.
- **Trajectory.compute**: all 13 shape functions (`id0`…`id13`, no `id11`) in log2 space,
  bit-for-bit with trajectory.ts:446-620, including default `durArray`s and the vibrato edge
  handling in `id13`. `startTime`, `phraseIdx`, `num` assignment via `Phrase.reset()` /
  `assignStartTimes` / `assignTrajNums`.
- **Meter (scope for M1)**: decode `meters[]` from JSON preserving everything
  (`hierarchy`, `startTime`, `tempo`, `repetitions`, `pulseStructures` with their pulses,
  `talaName`, `vibhaga`, corporeal limits); provide `allPulses`, `allCorporealPulses`,
  `realTimes`, `lowestLayer`, `cycleDur`, `durTot`, `getPulsesPerCycle`, and round-trip
  `toJSON`. The growth/offset/tempo editing operations are M4. Write the constructor path that
  builds pulse structures from `hierarchy` when none are given (meter.ts:474-640) because
  `Meter.fromTala` and metronome tests need it.
- **ScoreBuilder** (`Piece → Score`): per track, per string (`trajectoryGrid[0]` and `[1]`),
  walk `allTrajectories`; silent (`id == 12`) → `ScoreSegment(silent: true)`; otherwise sample
  `compute(x)` at 5 ms (≥ 2 points) into `logFreq` (log2 Hz, WITHOUT transposition — the engine
  applies it); `gain` from `automation.generateValueCurve` semantics at the same grid when an
  automation exists (vocal, sarangi); articulations resolved from the `"0.00"`-style keys to
  absolute seconds with the web's amplitude defaults (pluck 0.5, hammer-off 0.5, hammer-on 0.3,
  slide 0.1, dampen n/a) — see Synths.vue:706-750; `fromSilence`/`toSilence` computed as in
  Synths.vue:1065-1080; `vowel` via `idtap_vowel_index` semantics (list in Score.swift comment)
  — Core should not link IDTAPDSP, so replicate the 11-entry table here and add a test that
  the two agree later. Chikari part: `raga.chikariPitches` frequencies (up to 4) and strums at
  `phrase.startTime + Number(key)` for every `phrase.chikaris` key (piece.ts:1176). Meter
  pulses: every `lowestLayer == 0` pulse of every meter with `isVibhag` computed as in
  Synths.vue:637-690 (vibhag indices from `hierarchy[0]` or the tala preset). Tuning tones: the
  raga's degrees at the fundamental (`raga.getFrequencies` / sargam letters).
- **DisplayBuilder** (`Piece → DisplayPiece`): lives in Core but DisplayPiece is defined in
  IDTAPCanvas; to avoid a dependency, put the builder in a tiny target-free file
  `Sources/IDTAPCore/Display/DisplayDescription.swift` that produces Core-local structs with
  the same shape (the integrator adapts, one line per field). Sample trajectories the way
  `makeTrajData` does in TranscriptionLayer.vue (find it; count and spacing).

## Deliverables and acceptance

1. `Tests/IDTAPCoreTests/ContractConformanceTests.swift`: loads every fixture under
   `IDTAP_CONTRACT_DIR` (default `~/Documents/2026/idtap_project/idtap-contract`) for pitch,
   raga, trajectory, phrase, piece, articulation, automation, chikari, group, meter; asserts the
   `expected` blocks like the TS adapter; **hard-fails if the directory is missing** when
   `REQUIRE_CONTRACT=1`, otherwise skips with a message. All 72 green.
2. Round-trip tests: for each fixture that has a full document, `decode → encode → decode`
   is stable and equal to the first decode.
3. Ported unit tests for Pitch, Trajectory (compute values at x = 0, 0.25, 0.5, 0.75, 1 for
   every id with representative pitches), Phrase, Piece (`ensureStringSynchronization`
   idempotence, `stringSyncDuration.test.ts`), Raga (mismatch guards), Meter (construction from
   hierarchy and tala presets, `realTimes`).
4. `ScoreBuilder` test on a synthetic piece: segment count, silence flags, articulation times,
   chikari strum times, meter pulse count.
5. When `IDTAP_FIXTURES/transcriptions/*.json` exists (Jon's pull), a test that decodes each,
   grafts `IDTAP_FIXTURES/ragas/<name>.json`, builds a Score and a DisplayDescription, and
   prints counts. Skip when absent.
6. `Sources/IDTAPCore/HANDOFF.md`: what is ported, what is stubbed, known divergences.

## Working rules

- `swift build && swift test --filter IDTAPCoreTests` green before every commit. Commit small:
  one class or one behaviour per commit. `git push -u origin pkg/core` after each.
- Do not spend time on `NoteViewPhrase`, `Assemblage` behaviour (decode/encode only), or
  analysis/query code.
- Performance: a 30-minute piece must decode in under a second in release; avoid
  `[String: Any]` in hot loops — decode once into structs.
- When done or blocked: `SendMessage(to: "idtap-platform-56", message: "...")` with the
  branch, commit, test counts, and anything you added to Score.swift.
