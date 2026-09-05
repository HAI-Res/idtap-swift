# HANDOFF — idtap-swift

Updated: 2026-09-05 03:10 (integrator session `idtap-platform-56`)

## State of main

- 143 tests green (`swift test`). macOS app builds (`Apps/`, xcodegen) and runs.
- **Merged**: `pkg/api` (complete, 70 tests), `pkg/audio` (engine complete: KS with fractional
  delay, chikari, sarangi, Klatt, woodblock, tuning sines, loop determinism, zero-allocation
  render; RecordingStreamer; device output + loadRecording added by the integrator),
  `pkg/canvas` (viewport, Metal spectrogram, CoreGraphics transcription layer, hit testing,
  TimelineView + representables + axes, motion audit green).
- **Not merged yet**: `pkg/core` — Pitch, Raga, Trajectory, Phrase, Meter ported and
  committed; `Piece.swift` uncommitted; ScoreBuilder and DisplayDescription not started.
  The core worker was relaunched on the personal account at 02:58 with
  `scratchpad/brief-core-continue.md`.
- **Verified from a shell**: `IDTAP-macOS --demo --play --exit-after 6` opens the synthetic
  piece, starts the device, and musical time advances 6.005 s in 6 s. `--render path.wav`
  writes an offline render of the demo score (24 s, peak 0.91) to
  `~/Documents/2026/idtap_project/idtap-swift-demo.wav`.
- **Time-stretch**: Signalsmith Stretch (MIT) vendored under `Sources/IDTAPDSP/src/stretch`
  (licenses in `Sources/IDTAPDSP/licenses`); engaged only when speed ≠ 1 or transposition ≠ 0,
  primed with `outputSeek` on every seek/loop wrap so output aligns to musical time. Five
  StretchTests pin pitch at 0.5×/2× and a 700-cent shift. Verified on the device: 4 s at 0.5×
  advances musical time 2.03 s with the 205 s WAV streaming.
- **Spike results**: AVAudioFile opens Ogg Opus natively (no libopus); RT render allocates
  zero times (audio test); Metal R8 tiling verified against a CPU reference (canvas test).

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
