# idtap-swift — engineering plan

Native macOS editor and iPad player for IDTAP. Scoping study (the why): the artifact
"IDTAP in Swift" (2026-09-04) and `~/Documents/2026/MIT/projects/idtap/idtap-swift-port-scope.html`.
This file is the how. It is kept current; HANDOFF.md is the where-we-are.

## Non-negotiables

1. **One sample clock.** All mixing, synthesis, transport and time-stretch happen in one C++
   render callback behind a C ABI (`Sources/IDTAPDSP/include/idtap_dsp.h`). AVAudioEngine only
   supplies the device. No AudioParam-style timelines, no per-node graphs.
2. **Nothing on screen translates smoothly.** The timeline view owns its viewport, scrolls in
   quantised steps, and never lives inside a platform scroll view. Opacity fades are fine.
   `CATransaction.setDisableActions(true)` around every layer mutation. SwiftUI only for chrome.
3. **The contract is the safety net.** `IDTAPCore` passes every idtap-contract fixture before
   any UI is built on it. The Swift model is the third implementation; drift is the risk.
4. **Checkpoint constantly.** Commit at every green step with a message that says what is
   true now. Push the branch. Keep the package's HANDOFF.md current. Never leave the tree
   mid-refactor; if the budget runs out, the last commit must build and test.

## Packages and ownership

| Package | Owner (fleet session) | Branch | Depends on |
|---|---|---|---|
| `IDTAPScore` | integrator | main | — |
| `IDTAPCore` | `swift-core` | `pkg/core` | IDTAPScore |
| `IDTAPDSP` + `IDTAPAudio` | `swift-audio` | `pkg/audio` | IDTAPScore |
| `IDTAPCanvas` | `swift-canvas` | `pkg/canvas` | IDTAPScore |
| `IDTAPAPI` | `swift-api` | `pkg/api` | — |
| `Apps/IDTAP` (SwiftUI shell, integration) | integrator | main | all |

Shared files (`Sources/IDTAPScore/Score.swift`, `Sources/IDTAPDSP/include/idtap_dsp.h`,
`Package.swift`, the stub public surfaces in `Canvas.swift` and `Client.swift`) are the
interfaces. A worker may ADD to them (new fields with defaults, new functions). A worker may
not rename or remove without messaging the integrator (`SendMessage` to `idtap-platform-56`).

Workers work in git worktrees under `~/Documents/2026/MIT/projects/idtap/idtap-swift-wt/<name>` on
their branch and never touch another package's directory. The integrator merges branches into
main as they go green (fast-forward or merge commit; no rebasing other people's branches).

## Interfaces in one paragraph each

**Score** (`IDTAPScore`): pure data. Per track → per string → sorted segments carrying
uniformly sampled `logFreq` control points (log2 Hz), optional gain points, absolute-time
articulations, vowel index, and silence flags; per track an optional chikari part with up to
four string frequencies and strum events; global meter pulses and tuning tones. Core builds it,
the engine plays it, nobody else reads it.

**Engine ABI** (`idtap_dsp.h`): create/destroy; `set_score` (copies); recording PCM pushed by
Swift into a ring (`recording_push`/`writable`/`wanted_position`); transport
(play/pause/seek/speed/transposition/loop); mix gains; `audition`; `render(l, r, n)` on the
audio thread; `musical_time` atomic readback; vowel index lookup; ABI version.

**Canvas** (`IDTAPCanvas`): `Viewport` (time × log2 Hz), `DisplayPiece` (sampled trajectory
polylines, sargam lines, markers), `SpectrogramData` (uint8 rows × cols), `MelographData`,
`PlayheadStyle`; `TimelineView` (NSView/UIView) that draws synchronously and exposes
`stepScroll`, `zoom`, `setPlayhead`, and hit-testing callbacks.

**API** (`IDTAPAPI`): `IDTAPClientProtocol` with sign-in, transcription list, raw JSON for
transcription / raga rules / audio recording, and a media downloader that caches by audio ID.

## Milestones

M0 (done) Skeleton builds and tests on main.
M1 Each package green on its branch against its brief's acceptance tests, HANDOFF.md written.
M2 Integrator merges; `Apps/IDTAP` (macOS) signs in, lists transcriptions, opens one, draws
   spectrogram + transcription, plays recording + synths with block playhead.
M3 iPad target builds and plays a downloaded piece offline.
M4 Editor interactions (separate plan, after Jon has used M2).

## Test data

Fixtures live OUTSIDE the repo at `~/Documents/2026/MIT/projects/idtap/idtap-fixtures/` (override
with `IDTAP_FIXTURES`). `scripts/pull-fixtures.sh` fills it from the CSAIL box; it needs an
interactive shell with the 1Password ssh agent, so Jon runs it. Until it has run, tests use
synthetic data and the contract fixtures at `~/Documents/2026/MIT/projects/idtap/idtap-contract`
(override with `IDTAP_CONTRACT_DIR`).

The reference web implementation is read-only at
`~/Documents/2026/MIT/projects/idtap/idtap-platform` (`src/ts/model`, `src/js/meter.ts`,
`src/audioWorklets`, `src/comps/editor/**`, `server/*.ts`). Read it; never edit it from here.

## Day-one spikes (folded into the briefs)

Opus via AVAudioFile (audio), RT-safe render with no allocations (audio), Metal R8 tiling of a
361 × 120k matrix (canvas), quantised viewport (canvas), contract fixtures in XCTest (core),
loopback sign-in (api).
