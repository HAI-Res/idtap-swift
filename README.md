# idtap-swift

A native macOS editor (with an iPad target) for [IDTAP](https://swara.studio), the Interactive
Digital Transcription and Analysis Platform for Hindustani music. It is the third
implementation of the IDTAP model, after the web app and the Python client. It reads and
writes the same documents, and the shared `idtap-contract` fixtures keep the three
implementations in agreement.

![The macOS editor on Babul Mora](docs/img/editor-babul-mora.png)

## Where it stands (assessed 2026-11-05; last work 2026-10-26)

**The macOS app opens, plays and edits real transcriptions.** It has never been signed in
against swara.studio, so nothing has been saved to the real server yet.

| | state |
|---|---|
| Build | `swift build` and the macOS app build clean (Xcode 27.2, Swift 6.4). `scripts/typecheck-ios.sh` is clean against the iOS SDK. |
| Tests | **599 pass, 2 skipped** (the drawing benchmarks), across Core 243, Audio 182, API 110, Canvas 64. The `idtap-contract` fixtures pass. `RealTranscriptionTests` runs on all 15 real pieces in `../idtap-fixtures`. |
| Real data | All 15 real pieces decode, round-trip, open in the app, download their recording, spectrogram and melograph (public routes, no sign-in), and reach Ready. |
| Branches | Everything is on `main`. `pkg/*` and `vibrato-v2` are fully merged. Their branches remain, but the worktrees were removed. |

### What is built

- **Model (`IDTAPCore`).** The whole web model, ported: pitch, raga, trajectory, phrase,
  piece, meter, articulations, chikari, groups, sections, assemblages. Every type round-trips
  its JSON and keeps unknown keys. Vibrato v2 (PROP-6, contract 0.2.0) is included. Also
  ported: the analyzer's query engine and the spreadsheet extractor.
- **Editing (`IDTAPCore/Edit`, wired into the app).** Each operation is ported from
  `TranscriptionLayer.vue` / `EditorComponent`, and the source lines are cited in
  `Sources/IDTAPCore/HANDOFF.md`. The operations:
  - insert and delete trajectories, draw new ones, retype a trajectory's shape
  - drag and nudge dots, with the sargam and meter magnets; change slope
  - add, delete and nudge phrase divisions; set sections and phrase categorisation
  - groups, chikaris, vowels and consonants, vibrato, dampen
  - edit raga rules and tuning, edit meters
  - copy and paste; undo and redo
  - crash-safe drafts, plus a pre-save validation and a server-conflict check that shows a
    summary of the differences.
- **Audio (`IDTAPDSP` in C++ behind a C ABI, `IDTAPAudio`).** All mixing, synthesis,
  transport and time-stretch run in one render callback with one sample clock. Voices:
  sitar (Karplus-Strong), chikari, sarangi, vocal (Klatt), metronome, tuning drones. The
  recording is time-stretched with Signalsmith Stretch, and the transport has loops, speed
  and transposition. An edit during playback retunes the sounding note instead of cutting
  it with a click.
- **Drawing (`IDTAPCanvas`).** Metal and CoreGraphics. The viewport scrolls in quantised steps
  and nothing on screen moves smoothly (the motion rule). It draws the spectrogram,
  melograph, trajectories, sargam lines, phrase and section marks, meters and the overview
  strip. Touch targets and hit-testing are in place for the iPad.
- **Server client (`IDTAPAPI`).** The macOS sign-in flow (browser, loopback, PKCE) and the
  keychain token store. Also: the library, create, clone, delete and permissions; uploads;
  audio events; catalogues; collections; the spectrogram and melograph jobs; and a media cache
  with resume. All of it is tested against a mock server, none of it against the real one.
- **App (`Apps/IDTAP`, SwiftUI chrome).** The layout follows the web editor: a menu bar, a mode
  row, the timeline, the controls panel (mix, labels, meter, assemblage, analyze), and a
  transport bar. Web parity was checked side by side in a read-only web harness
  (`scripts/web-harness.mjs` and `scripts/webshot.sh`): the opening view, the axes, the phrase
  row, the shape tiles. The known deliberate differences from the web are listed in
  `HANDOFF.md`.

### What is not done or not verified

1. **Never run against swara.studio.** Sign-in, library listing and Save have to be tried by
   a person at the Mac: `swift run IDTAPAPISmoke --signin`, then the app's Save.
2. **iPad sign-in needs server PR
   [idtap-platform#50](https://github.com/HAI-Res/idtap-platform/pull/50)** (custom-scheme
   redirect), which is still open. macOS needs no server change. The iPad target typechecks
   but has not been run on a device (milestone M3).
3. **No bug bash on a real piece yet.** Tests and screenshots cannot see interaction bugs. The
   handoff names this as the best next step, along with listening to an edit made during
   playback.
4. **`IDTAP_KEY_TEST=1`** (whether the keyboard controls fire) needs the app frontmost and the
   screen unlocked.
5. A few web editing behaviours still lack Core tests (`docs/reviews/2026-09-08-audit.md`,
   "Core editing").

### Found on the web side while porting (not fixed there)

- **The web's Yaman fix was never pushed.** In the web editor, the database's raga rules
  overwrite a piece's stored rule set, so swara.studio may still be unable to open saved
  Yaman pieces. The fix, commit `7b510d2e`, exists only on a local branch,
  `fix/raga-ruleset-overwrite`, in `../idtap-platform`, with no PR. This port has its own
  fix for the same bug.
- Every web save of a multi-track piece appends `tracks − 1` empty rows to `sectionCatGrid`.
  The port copies this on purpose, so its saves match the web's. The bug is not filed.
- The web editor hangs on two of the 15 real pieces ("Z.M Dagar Puriya Taalim" and "Dagar Brother
  Senior Todi Alap (vocal)"). It was seen only in headless Chrome, and the cause is unknown. The Swift app
  opens and plays both. Details are in `HANDOFF.md`.
- Contract PR [idtap-contract#2](https://github.com/HAI-Res/idtap-contract/pull/2) (PROP-5:
  edit round-trip and ruleset-mismatch fixtures) is still open.

## Build and run

Requires macOS 15+ and Xcode 26 or later. Targets macOS 15 and iPadOS 18; the iOS platform
must be installed in Xcode to build the iPad target.

```bash
swift build && swift test                                              # 599 tests
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test     # plus the contract fixtures
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS -derivedDataPath /tmp/idtap-dd build
```

Scripted runs use environment variables (AppKit swallows some argv combinations). Run the
binary directly, with output redirected to a file:

```bash
BIN=/tmp/idtap-dd/Build/Products/Debug/IDTAP-macOS.app/Contents/MacOS/IDTAP-macOS
IDTAP_NO_KEYCHAIN=1 IDTAP_PIECE=../idtap-fixtures/transcriptions/645ff354deeaf2d1e33b3c44.json \
  IDTAP_SNAPSHOT=/tmp/s.png IDTAP_SNAPSHOT_DELAY=5 IDTAP_EXIT_AFTER=8 $BIN > /tmp/s.log 2>&1
```

Other switches:
- `IDTAP_DEMO=1`, `IDTAP_PLAY=1`: open the demo piece; start playback.
- `IDTAP_RECORDING=<file>`, `IDTAP_SPEED=0.5`, `IDTAP_RENDER=out.wav`: play a recording file,
  set the speed, render to WAV.
- `IDTAP_NO_MEDIA=1`: skip the recording, spectrogram and melograph downloads.
- `IDTAP_EDIT_TEST=1`: run a headless pass of every edit operation.

Test data lives outside the repo, beside it: `../idtap-contract` (fixtures) and
`../idtap-fixtures` (real pieces; override with `IDTAP_FIXTURES`). The reference web
implementation is `../idtap-platform`; it is read-only from here.

## Layout and docs

```
Sources/IDTAPScore    the score the engine plays (pure data)
Sources/IDTAPCore     the model, editing, analysis, display description
Sources/IDTAPDSP      C++ engine and voices behind include/idtap_dsp.h
Sources/IDTAPAudio    AVAudioEngine device, recording reader, transport
Sources/IDTAPCanvas   the timeline view (Metal + CoreGraphics), overview strip
Sources/IDTAPAPI      the swara.studio client; IDTAPAPISmoke is the manual server smoke test
Apps/                 the SwiftUI app (xcodegen project.yml)
```

- `HANDOFF.md`: where things stand in detail, updated at every checkpoint (latest 2026-10-26).
- `PLAN.md`: the engineering plan and its rules (one sample clock, no smooth motion, the
  contract as the safety net).
- `Sources/*/HANDOFF.md`: references for each package.
- `docs/reviews/`: the 2026-09-05 document-layer review and the 2026-09-08/09 accuracy audit.
- `docs/briefs/`: the original per-package briefs.

Third-party: Signalsmith Stretch and Signalsmith Linear (MIT), vendored under
`Sources/IDTAPDSP/src/stretch`, with licenses in `Sources/IDTAPDSP/licenses`.
