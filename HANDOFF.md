# HANDOFF — idtap-swift

Updated: 2026-09-05 12:10 — main at 515 tests (integrator session `idtap-platform-56`)

## State of main

- 143 tests green (`swift test`). macOS app builds (`Apps/`, xcodegen) and runs.
- **Merged**: `pkg/api` (complete, 70 tests), `pkg/audio` (engine complete: KS with fractional
  delay, chikari, sarangi, Klatt, woodblock, tuning sines, loop determinism, zero-allocation
  render; RecordingStreamer; device output + loadRecording added by the integrator),
  `pkg/canvas` (viewport, Metal spectrogram, CoreGraphics transcription layer, hit testing,
  TimelineView + representables + axes, motion audit green).
- **Merged `pkg/core`** (107 tests): full model, Piece.fromJSON healing, all 72 contract
  fixtures, ScoreBuilder, DisplayDescription with the web's marker semantics. The app's
  `DefaultPieceProvider` runs the real pipeline; every contract piece fixture loads and plays
  (`IDTAP_PIECE=<fixture.json> IDTAP_PLAY=1 IDTAP_EXIT_AFTER=2 IDTAP-macOS`).
- **Verified from a shell** (controls are ENVIRONMENT variables because AppKit swallows some
  argv combinations): `IDTAP_DEMO=1 IDTAP_PLAY=1 IDTAP_EXIT_AFTER=6 IDTAP-macOS` plays the
  synthetic piece; `IDTAP_RECORDING=<wav> IDTAP_SPEED=0.5` streams a real file at half speed;
  `IDTAP_RENDER=out.wav` writes an offline render of the demo score
  (`~/Documents/2026/idtap_project/idtap-swift-demo.wav`). Run the binary directly with output
  redirected to a file, not through a pipe.
- **Time-stretch**: Signalsmith Stretch (MIT) vendored under `Sources/IDTAPDSP/src/stretch`
  (licenses in `Sources/IDTAPDSP/licenses`); engaged only when speed ≠ 1 or transposition ≠ 0,
  primed with `outputSeek` on every seek/loop wrap so output aligns to musical time. Five
  StretchTests pin pitch at 0.5×/2× and a 700-cent shift. Verified on the device: 4 s at 0.5×
  advances musical time 2.03 s with the 205 s WAV streaming.
- **Spike results**: AVAudioFile opens Ogg Opus natively (no libopus); RT render allocates
  zero times (audio test); Metal R8 tiling verified against a CPU reference (canvas test).

## M4 (editing) — started

- Core has the editing operations as pure model ops with tests (`Sources/IDTAPCore/Edit/`):
  insert silent/fixed left/right, delete, phrase division insert/delete, drag-dot move/nudge,
  slope, groups. Chikari, phrase-div nudge, re-typing, vowels/consonants and sections are in
  progress on `pkg/core`.
- App: click selects a trajectory (shift extends), Delete removes, Edit Transcription menu
  inserts silence/fixed and nudges slope (`[`/`]`), Undo/Redo are value snapshots of the
  Core piece, Save (⌘S) posts `piece.toJSON()` to `/updateTranscription` when the summary
  says the user may edit. Verified from the shell with `IDTAP_EDIT_TEST=1`.
- Drag dots: the canvas draws the selected trajectory's control points (`DragHandle`), shows a
  hollow ghost under the pointer while dragging, and applies `moveDragDot` on release only, so
  nothing on screen moves autonomously. Verified from the shell.
- Right-click menus on trajectories (change type, vowel/consonants on vocal tracks, dampen,
  inserts, delete), on phrase divisions (section toggle, nudge, delete), on chikaris (remove)
  and on the background (add division / chikari). Edit modes: Select, Phrase divisions,
  Chikaris. Arrow keys nudge the selected dot (⌥ ×5, ⇧ raga snap); edits audition the pitch.
- Draw mode: clicks place points (shown as handles, draggable, click to drop), Return commits
  them as the chosen shape via Core's insertTrajectory; ⌘C/⌘V copy the selection and paste
  at the playhead on the editing track. Shift-drag rubber band selects; vibrato popover.
- Loop region: drag on the time axis, or on the timeline in the "Loop region" mode, sets the
  loop points (drawn as a translucent band); hover fills a fixed-corner tooltip (time, Hz,
  cents from Sa, trajectory name/duration/phonemes/sargam); Display panel can label the axis
  in recording time for excerpts.
- Meter mode: the pulses of the meter under the playhead are drag handles on the Sa line
  (release calls offsetPulse); Analyze… runs Core's Query (category / designator /
  segmentation) and lists matches with Go and Loop buttons. Region edges are draggable.
- Labels…: phrase category checkboxes (five groups) and ad-hoc labels for the phrase under
  the playhead; section top level and the four choice groups for its section.
- Mix panel tuning: Sa frequency field and per-degree cents steppers (Core's setSaFrequency /
  setRagaCentsDeviation realign every pitch; drones, sargam lines and tuning tones follow).
  Assemblages… and Labels… panels cover assemblage and phrase/section editing.
- Second string: a Main/Second picker targets draw and paste at the jor/second string. Save
  runs Piece.validate() first and, if the server's dateModified moved since the document was
  opened, refuses once with a difference summary (Save again overwrites).
- Not done: live audition while dragging, the Analyzer's pitch-sequence categories (need a pitch picker), multi-piece
  queries, raga rule toggles UI (Core has setRagaRule).

## Contract

- PROP-5 (edit round-trip fixtures + RAGA-2 mismatch fixtures) proposed from this repo:
  https://github.com/HAI-Res/idtap-contract/pull/2 (branch `prop5/edit-and-ruleset-fixtures`,
  worktree `../idtap-swift-wt/contract-prop5`). The Swift suite replays them
  (`ContractProposalTests`); the contract's validator does not know the new entities yet.
- Drafts: every edit writes the piece JSON to Application Support; the header offers
  Restore/Discard when a draft exists for the opened transcription; Save discards it.

## M3 (library management) — started

- Library rows have a context menu: Open, Clone…, Rename… (editors), Make Publicly Viewable /
  Make Private and Delete… (owners only, as the server enforces), Add to Collection ▸
  (editable collections). Meter panel (Meters…) adds a tala at the playhead and edits
  tempo/start/cycles; meter pulses have a context menu.
- None of the write routes has been exercised against the real server yet (mock-tested only).

## Numbers worth knowing

- Audio (release, 256-frame blocks, µs per block): sitar string 5.2, sitar + jor + chikari
  7.9, sarangi 3.2, Klatt 4.7, metronome 2.0, seven drones 5.6, recording at unity 0.6,
  recording stretched 19.9, full 4-track score + metronome + drones 33 (52 with a stretched
  recording) — about 1 % of one core. All eleven Klatt vowels land within 6 % of the table.
  Two recording-seek bugs (converter EOF latch, stale ring after seek) fixed with end-to-end
  tests.

- Canvas (M4 Max, release, `IDTAP_BENCH=1 swift test -c release --filter DrawingBenchmark`,
  30-min synthetic piece, 3000 trajectories, 3938 markers, 1600×900): 5-minute window frame
  6.2 ms (trajectories 3.6, markers 1.3, melograph 1.0); whole piece 22 ms; spectrogram
  361×120,000 uploads in 9 ms and redraws in 0.2 ms at any zoom. Snapshot test writes
  `timeline-scene.png` to the scratch dir (`IDTAP_SNAPSHOT_DIR` to choose).
- iOS: the 26.5 SDK is installed (only the simulator platform is missing), so
  `bash scripts/typecheck-ios.sh` typechecks the UIKit half of every package.

- Decode path (core PerformanceTests, 37-minute synthetic piece, 3,334 trajectories, 6.7 MB
  JSON), release: parse 31 ms, Piece.fromJSON 19 ms, ScoreBuilder 25 ms, DisplayDescription
  17 ms, encode 120 ms. Debug is 4–8× slower and still under a second end to end.
- Possible web bug found on the way: SpectrogramLayer.vue applies no excerpt offset, so for
  excerpt pieces the web shows the whole recording's spectrogram against excerpt-relative
  transcription times. The native app slices the columns. Worth a platform issue; not filed.

## 10:45 — work-account limit again (resets 12:20)

audio (synth conformance harness: voices/engine edits uncommitted), canvas (region move +
OverviewStrip.swift uncommitted), api (AudioEvents.swift, Catalogues.swift uncommitted) are
idle until 12:20; their committed work is pushed. Core continues on raga/tuning editing.
App gained Assemblages… (create, strands, add/move/remove phrases) and Labels… panels.

## 07:20 resume

All four workers are running again (work-account trio resumed on their own at 07:20; core on
the personal account). Each was told to merge main first. In flight: core = insertTrajectory
from clicked points + clipboard (uncommitted files in its worktree); audio = CPU numbers,
Klatt vowel check, articulation parity, HANDOFF; canvas = marker glyph rendering incl.
`position`, snapshot PNG, timings, touch equivalents, HANDOFF; api = offline list cache,
display settings routes, recordings list, HANDOFF.

Since 06:10 on main: shift-drag rubber-band selection (⌘ to add), vibrato editor popover.

## Session limits tonight

Personal account limit hit 00:35 (reset 02:20); work account limit hit ~01:45 (reset 07:20).
Workers `swift-audio`, `swift-canvas`, `swift-api` are idle on the work account until 07:20;
their remaining brief items are small (package HANDOFF.md files, CPU measurements, canvas
snapshot PNG, API offline list cache).

## Blocked on Jon

- `bash scripts/pull-fixtures.sh` (ssh agent). A 205 s WAV of the Begum Akhtar recording
  already exists locally at `idtap-platform/direct_download_645fee31deeaf2d1e33b3c41.wav`.
- Browser sign-in for the first run against swara.studio (`Sign in with Google` in the app,
  or `swift run IDTAPAPISmoke --signin`).
- iOS 26.5 platform install if the iPad target should build.
- Listen to `idtap-swift-demo.wav` and say whether the sitar/chikari/metronome sound right.

## Integration steps remaining (integrator)

1. When `pkg/core` lands: merge; implement `DefaultPieceProvider` in
   `Apps/IDTAP/Document/PieceProvider.swift` (graft rules → `Piece.fromJSON` → `ScoreBuilder`
   → display description → `DisplayPiece`), and `LoadedTrack` mapping.
2. Run against a real transcription with Jon signed in; fix what breaks.
3. Tag `m2`.

## 2026-09-05 13:30 — the picture was upside down; the editor screen now follows the web app

**The orientation bug.** `TimelineView.contentLayer` had `isGeometryFlipped = true`. Core
Animation already hands a layer delegate a top-left-origin context, so that flipped it a second
time: every trajectory was drawn mirrored about the middle of the plot. A rising phrase fell,
which is why Jon heard the audio going the opposite way from the drawing. The earlier
`textMatrixFlipped` change made the letters readable inside that mirrored space and so hid the
geometry error. Fix: no `isGeometryFlipped`, draw with `flipped: true, textMatrixFlipped: true`.

How it was pinned down, because reasoning about CA's context conventions went round in circles
three times: draw a magenta band at `viewport.logFreqMax - 0.05` and a cyan one at
`logFreqMin + 0.05` through the same transform `r.draw` uses, then screenshot the running app.
Magenta at the bottom means mirrored. `IDTAP_SNAPSHOT=out.png IDTAP_SNAPSHOT_DELAY=6` writes a
PNG of the window through the real view hierarchy, and `screencapture -x -R<x,y,w,h>` (window
bounds from System Events) captures the live window — both now work and are the fastest way to
see what the app actually draws.

`OrientationTests` drives the layer's delegate with the context CA supplies, covers the bitmap
path, and fails if the content layer is ever geometry-flipped again.

**The editor screen** is rebuilt from the web's own templates and CSS:
`EditorScreen.swift` (nav bar, mode tiles, plot with the time axis on top and the pitch axis at
the left, 240-pt control box, 200-pt controls panel, player bar), `NavBarView.swift`,
`PlayerBar.swift` (8-pt progress strip, back/play/forward, eight icon boxes choosing the panel),
`ControlBoxView.swift` (Loop / Playhead Return / Meter Magnet / Sargam Magnet, Reset Audio and
Save, the trajectory shape tiles), `WebTheme.swift` (palette, metrics, the web's icons from
`Apps/IDTAP/Resources/icons`, `WebCheckbox`, `WebButtonStyle`). `MixPanel` follows
SynthesisControls.vue: a box per instrument with short horizontal sliders, then VERTICAL sliders
for recording gain, pitch shift, region speed and metronome. `PlayerView.swift` and
`TransportBar.swift` are gone.

**Scrolling.** Wheel and trackpad scrolling are off by default
(`TimelineConfiguration.wheelScrollingEnabled`, toggle in the Display panel). The view moves in
deliberate steps: arrow keys, the axis buttons, the overview strip.

**Still open:** the local commit is not pushed (the push was refused by the permission
classifier — run `git push origin main` from the repo). Meter pulses draw as a band at the
bottom rather than full-height lines. The in-plot tooltip plate sits over the bottom-left of the
picture. Download and Share panels are placeholders.
