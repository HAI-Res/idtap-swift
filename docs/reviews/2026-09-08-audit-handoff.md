# Audit handoff — idtap-swift, 2026-09-08 23:45 (session idtap-swift-af, paused mid-audit)

Jon asked for a full accuracy audit of the port ("check whether it really does what is intended").
This session got through orientation and the app layer; the deeper per-package checks are not
started. Resume by reading this file, then continue from "What is left".

## State of the repo (verified tonight)

- `main` = 667cb02, clean, **2 commits ahead of origin/main, not pushed**.
- `swift build && swift test`: **539 tests, 0 failures, 2 skipped** (RealTranscriptionTests skips:
  `~/Documents/2026/idtap_project/idtap-fixtures/` is empty — `scripts/pull-fixtures.sh` never ran).
- Contract fixtures: `IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test --filter Contract`
  passes (11 test methods, all 72 fixture files).
- macOS app builds: `cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS -configuration Debug
  -derivedDataPath <dd> build` → BUILD SUCCEEDED. Binary was at
  `<scratch>/dd/Build/Products/Debug/IDTAP-macOS.app/Contents/MacOS/IDTAP-macOS` (scratch dir is
  session-specific; rebuild).
- Worktrees (`../idtap-swift-wt/{api,audio,canvas,core}`): audio/canvas/core are fully merged into main
  (0 ahead). **`pkg/api` has 1 unmerged commit** `eced9e0 wip(api): audio events and catalogues written
  but untested` (+920 lines: AudioEvents.swift, Catalogues.swift, MockServer additions). Nothing dirty
  in any worktree.
- No other fleet session is working on this repo (checked `fleet status`).
- The `/session/desktop/exchange`, `/session/me`, `/session/logout` routes the Swift client uses DO exist
  in `idtap-platform/server/authRoutes.ts` (I checked because the route grep of `server/*.ts` missed
  them — they are on a router, not `app.*`).

## What was reviewed and found OK

- `docs/reviews/2026-09-05-document-layer.md` lists 16 findings. Commit 541668f fixed 1–7, 10–13, 15
  (verified by reading `Apps/IDTAP/Document/DocumentSession.swift`). Still open: #8/#9/#14 (simplifications,
  harmless) and #16 (DemoPiece has `model: nil`, so the demo is uneditable — by design, `canSave` excludes it).
- The editor-screen rebuild (57b8f95) did not lose functionality: Labels/Meter/Assemblage/Analyze panels
  live in `Apps/IDTAP/Views/MixPanel.swift`; context menus, draw mode, drag handles, clipboard, drafts,
  conflict check are all in DocumentSession.
- Headless edit test on a contract fixture works end to end:
  `IDTAP_PIECE=<contract>/fixtures/piece/hygiene-unicode-title.json IDTAP_EDIT_TEST=1 IDTAP_EXIT_AFTER=1 <bin>`
  (delete/undo/redo, insert silent, phrase division insert+delete, meter add/tempo/grow/drag/remove,
  labels, tuning, assemblage, query, chikari, retype, drag+nudge all report sane numbers).
- Snapshots (`IDTAP_SNAPSHOT=out.png IDTAP_SNAPSHOT_DELAY=4`) of the fixture and the demo piece look right:
  orientation correct (rising phrase rises), sargam lines + labels, plucks, phrase divisions, meter
  pulses, overview strip, control box, mix panel, player bar.
- ScoreBuilder timing convention matches Synths.vue: both strings are laid end to end with
  `getStarts(trajs.map(durTot))` from 0 (Synths.vue:841, 863, 968, 993); chikari at
  `phrase.startTime + key` (879); articulation amplitudes 0.5/0.5/0.3/0.1 (724–740); web `valueDur` 0.02
  vs Swift 0.005 (documented, finer is fine).

## Findings so far (NOT yet fixed — none of these were changed)

1. **Suspicious: drawing a trajectory into a silence reduced the sounding count.** In the edit-test log:
   `demo: draw silence=(0.0, 2.0) sounding before=5 after=4 msg=Copied 1`. Committing two points inside a
   silence should add one sounding trajectory (5→6), not remove one. `commitPendingPoints` → full
   rebuild (no track passed), so it is likely in `Piece.insertTrajectory`
   (`Sources/IDTAPCore/Edit/InsertTrajectory.swift:152`) or `settleAfterEdit`. Reproduce in a scratch Core
   test: load the fixture, delete trajectory 0 (leaves silence 0–2 s), `insertTrajectory(track:0,
   points:[(0.05, log2 246), (1.95, log2 369)], id:1)`, count non-silent trajectories before/after.
   Not yet reproduced in isolation — could also be a counting artefact of `sounding()` in
   `Apps/IDTAP/IDTAPApp.swift:191`. Check first.
2. **Incremental display update leaves stale/missing items** (`DisplayDescription.update`,
   `Sources/IDTAPCore/Display/DisplayDescription.swift:123`). It rebuilds only phrases whose index is in
   `changedPhrases` or whose start time moved. App call sites that pass `track:` but no `phrases:`
   (→ `changedPhrases ?? []`) and change nothing that moves a start:
   - `toggleSectionStart(track:phraseIdx:)` (DocumentSession:378, used by the marker context menu) —
     the sectionStart marker is not redrawn.
   - `nudgePhraseDivision(track:phraseIdx:by:)` (DocumentSession:383) — phrase p's start moves so p is
     rebuilt, but the trajectory that migrated into phrase p−1 (or out of it) had `phraseIdx == p` in
     the old polylines → removed and never re-added, since p−1's start did not move. A polyline
     disappears until the next full rebuild.
   - `deleteSelection` with a selection spanning several tracks passes `track: locs.first?.track` and
     the phrase indices of ALL tracks; other tracks' displays go stale.
   Simplest fix: in `LoadedPiece.make`, treat `changedPhrases == nil` as "whole track"
   (`DisplayDescription.update(prev, for:, changedTracks: [t])`), and rebuild neighbours p±1 for the
   nudge; or drop the incremental path for anything but drag-dot moves. Write a
   `RagaEditingAndDisplayUpdateTests` case for each before fixing.
3. Minor: `save()` requires the client to be the concrete `IDTAPClient` (cast chain in
   DocumentSession:819); fine today, worth a comment.

## What is left (the actual audit, in priority order)

1. Finish 1 and 2 above (reproduce, fix, test).
2. **Core editing ops vs the web** (`Sources/IDTAPCore/Edit/*` vs `src/comps/editor/TranscriptionLayer.vue`
   and EditorComponent.vue in `~/Documents/2026/idtap_project/idtap-platform`). Core's HANDOFF
   (`Sources/IDTAPCore/HANDOFF.md`, "Known divergences", items 9–12) lists deliberate divergences; check
   each is really benign and that nothing undocumented diverges. Priority ops: drag-dot (DragDot.swift),
   phrase divisions (PhraseDivisions.swift), retype (TrajectoryType.swift), second-string sync.
3. **ScoreBuilder vs Synths.vue**, remaining items: gain automation (`generateValueCurve`, Synths.vue:902,
   938, 1025 — vocal has a `max` argument at 1025 that Swift may not apply), Klatt vowel/consonant timing,
   metronome vibhag logic (`scheduleMetronome`), tuning drones, the `first` envelope path (irrelevant natively).
4. **Engine** (`Sources/IDTAPDSP/src/engine.cpp`, 1028 lines): transport/loop/seek, recording ↔ synth
   alignment under speed change and excerpt offset, RT-safety. Audio HANDOFF "Not done" lists: no jor
   voice difference, consonants silent, stale `stretchActive` after `recording_clear`.
5. **Canvas** (`Sources/IDTAPCanvas/TimelineView.swift` 1262 lines, `TimelineRenderer.swift`): coordinate
   mapping, hit testing thresholds, marker glyph placement vs TranscriptionLayer.vue `renderSargam` positions.
6. **API vs server** (`Sources/IDTAPAPI/*.swift` vs `idtap-platform/server/*.ts`): payload field names
   and query encodings per route (HANDOFF "Decisions worth knowing" says encoding differs per route). No
   write route has ever hit the real server. Decide whether to merge or drop `pkg/api`'s wip commit.
7. **Keyboard shortcuts** vs the web (grep `e.key ===` / `keydown` in EditorComponent.vue — I was about
   to run this when paused). App's are in `Apps/IDTAP/IDTAPApp.swift:22-110`.
8. Blocked on Jon: `bash scripts/pull-fixtures.sh` (real transcriptions → RealTranscriptionTests),
   browser sign-in (`swift run IDTAPAPISmoke --signin`), listening to `idtap-swift-demo.wav`.
9. Push main (`git push origin main`, 2 commits ahead).

## Useful commands

```bash
swift build && swift test 2>&1 | grep -E "Executed|error:|failed"
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test --filter Contract
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS -configuration Debug -derivedDataPath /tmp/idtap-dd build
BIN=/tmp/idtap-dd/Build/Products/Debug/IDTAP-macOS.app/Contents/MacOS/IDTAP-macOS
IDTAP_PIECE=../idtap-contract/fixtures/piece/hygiene-unicode-title.json IDTAP_EDIT_TEST=1 IDTAP_EXIT_AFTER=1 $BIN > /tmp/edit.log 2>&1; grep ^demo: /tmp/edit.log
IDTAP_DEMO=1 IDTAP_SNAPSHOT=/tmp/snap.png IDTAP_SNAPSHOT_DELAY=4 $BIN > /tmp/snap.log 2>&1
```

Run the binary directly with output redirected (AppKit swallows some argv; controls are env vars).
