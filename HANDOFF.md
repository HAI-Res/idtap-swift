# HANDOFF — idtap-swift

Updated: 2026-11-09 by the "idtap · 2nd claude" session (branch `raymond8`). The previous
version (2026-10-26, the real-data and web-parity night) is in git history; the 2026-09-08/09
audit is `docs/reviews/2026-09-08-audit.md`. Since 2026-11-10 `raymond8` is merged into `main`
(PR #3); new work branches from `main`.

## Branches

- `main`: the 2026-10-26 state (real data, web parity, save fix).
- `raymond8`: main plus the Mac app work below (about 30 commits), and model transcription.
  `bash scripts/install-app.sh` installs it as `~/Applications/IDTAP.app`.
- `raymond8-b` (a second worktree on Raymond's Mac): the "idtap · editor" session's trajectory-editor
  fixes (e.g. joining a Fixed and a vibrato, d6615c3), waiting for Raymond to try them, then
  merged.
  - Both branches install to the same app, and installing quits a running copy, so say so
    before installing.

## State of raymond8

- `arch -arm64 swift test --build-system native`: **642 tests, 0 failures, 3 skipped** (the
  drawing benchmarks and the opt-in server comparison). The shell here runs under Rosetta; a plain `swift test` builds arm64 test
  bundles that an x86_64 runner can't load.
- The macOS app builds (Debug and Release). `bash scripts/typecheck-ios.sh` is clean; it checks
  the packages, and the iPad target is still a player only.

## What raymond8 adds over main

- **Mac chrome**:
  - The menu bar replaces the web-style nav strip.
  - Back/Forward history, a Go menu and recents.
  - An unsaved-changes prompt on close, quit and sign-out; its buttons work (2188532).
  - One window per transcription, like Logic. A piece opens in at most one window, and one
    piece plays at a time.
- **Settings**: an overview strip or a scroll bar for moving through time; mouse wheel and
  trackpad scrolling; Reverse scroll and zoom direction (on by default).
- **Library**:
  - Every column sorts; the search box looks through every column (plain text or regex).
  - A click highlights a row. Right-click ▸ Delete / Move to Trash, and ⌫ too, both asking
    first.
- **On this Mac**: transcription files kept on the Mac.
  - Import JSON, edit offline, and ⌘S saves to the file.
  - Upload to swara.studio… makes a new private copy. It uploads the transcription only, not
    the audio.
  - New Transcription… (⌥⌘N) with an optional recording from the Mac, which is copied in and
    plays; Add Recording… adds one later.
- **Model transcription** (new today; `docs/model-integration.md`):
  - File ▸ Transcribe Recording… (⌥⇧⌘N), or the New Transcription sheet's "Transcribe the
    recording with the model" box, for Vocal (M)/(F).
  - It runs the pinned `rg_world_tx` code on this Mac and opens the result as a transcription
    on this Mac, with the recording attached.
  - Speed: about 35 s per minute of audio on an M3 Max, CPU.
  - Setup, once per Mac: `bash Tools/model/setup.sh`. It makes a venv in `~/idtap-model`, then
    copies the frozen model snapshot named by `Tools/model/PINNED.json` from the cluster
    (`slurm-login.csail.mit.edu`, ssh with a key; hai-res group). See `docs/model-integration.md`.
  - The decoding settings are pinned in `TranscriptionSettings.pinned` and in
    `~/idtap-model/PINNED.json`; the helper refuses a mismatch or a changed code copy.
    Re-pin deliberately with `Tools/model/model_pin.py update`, which shows the diff.
- **Editing**:
  - Live dot drags: the curve follows the pointer, and the magnet snaps on release.
  - Joined dots move both trajectories.
  - Divide into a Simple Multiple (2–8 parts), and split a Simple Multiple into separate bends.
  - Retyping a bend as a ladle adds its middle pitch.
  - Vibrato and slope are typeable, scrollable number boxes.
  - The shape grid highlights the current shape. Labels of nearby notes no longer overprint.
  - The timeline redraws every edited trajectory, not only edits that change counts (94dc591).
- **Help**: hover tooltips everywhere (the on-screen instruction notes are gone), and
  Inspector ▸ Keys & Mouse.

## Known gaps

- Recordings on this Mac get a spectrogram and melograph made on the Mac
  (`Sources/IDTAPAnalysis`). This happens in the background when the piece opens or a recording
  is added: about 1 s per 10 minutes in Release, cached in `~/Library/Caches/studio.swara.idtap/Local Media/`.
  - The spectrogram follows the server's recipe (essentia NSGConstantQ: 75–2400 Hz, 72 bins
    per octave, 361 rows, 15.1 ms columns). The bin width was fitted to the server's own
    pictures: correlation 0.90–0.94 on two recordings.
  - The melograph is YIN, not the server's Melodia. It has pitch at 70–79% of the server's
    points, and 78–80% of those are within 50 cents; most of the rest are octave slips.
  - Opt-in comparison against a cached server recording:
    `IDTAP_COMPARE_MEDIA=<media cache folder> swift test -c release --filter ServerComparisonTests`.
- Uploading audio to swara.studio isn't implemented. The API call exists but needs the
  recording-metadata form.
- Model transcription:
  - Mac only, and it needs the one-time setup above (Python venv about 900 MB, weights 417 MB).
  - There's no "higher quality" (reranking) option yet; it waits on the sealed check, job
    3009444.
  - Transcribing a region of an open piece isn't built yet.
- Synthetic drags in `IDTAP_DRAG_TEST` sometimes don't register when the app isn't frontmost;
  they report "0 changed".

## Still open from 2026-10-26 (web side, for Jon)

- The web's Yaman raga-rule fix (`7b510d2e`, `fix/raga-ruleset-overwrite` in
  `../idtap-platform`) was never pushed.
- Web bug, not filed: every web save of a multi-track piece appends `tracks − 1` empty rows to
  `sectionCatGrid`. The Swift port copies it on purpose (Core HANDOFF divergence 5).
- The web editor hangs on two real pieces (Z.M Dagar Puriya Taalim `662312ed57d58f0229e7d4ba`,
  Dagar Brothers Todi `68419d296a25a698220a2ff4`). This was seen only in headless Chrome
  through `scripts/web-harness.mjs`; the Swift app opens both.

## Scripted checks (environment variables; run the binary directly)

Hooks run only with `IDTAP_DEMO=1` (or `IDTAP_PIECE` / `IDTAP_OPEN`) set. Use a scratch
library with `IDTAP_LOCAL_LIBRARY_DIR` given as a resolved path (`/private/tmp/...`, not
`/tmp/...`): file URLs are compared, and the symlink makes them differ.

| Variable | Checks |
|---|---|
| `IDTAP_TRANSCRIBE_TEST=<vocal audio>` | model transcription end to end, plus Cancel (11 steps) |
| `IDTAP_LOCAL_MEDIA_TEST=<piece JSON>` + `IDTAP_LOCAL_MEDIA_AUDIO=<audio>` | spectrogram and melograph made for a recording on this Mac, then from the cache; `IDTAP_LOCAL_MEDIA_SERVER=<media cache folder>` adds the server's picture of the same view |
| `IDTAP_NEW_TEST=<audio>` | New Transcription, with and without a recording |
| `IDTAP_LIBRARY_TEST`, `IDTAP_LIBRARY_DELETE_TEST` | library search, sort, import, save, upload body; delete |
| `IDTAP_DRAG_TEST`, `IDTAP_DOT_SWEEP`, `IDTAP_NUMBER_TEST` | dot drags against the model; every shape's dots; number boxes |
| `IDTAP_NAV_TEST`, `IDTAP_MULTIWINDOW_TEST` | history and prompts; one window per piece |
| `IDTAP_EDIT_TEST`, `IDTAP_SNAPSHOT`, `IDTAP_PERF_TEST` | edits, screenshots, scroll timing |
| `IDTAP_SNAPSHOT` + `IDTAP_PANEL=Syllables` + `IDTAP_SELECT_AT=<s>` + `IDTAP_SYLLABLE_TEXT="xwe dê"` | writes each typed syllable as the Syllables panel does on Return (logged as `syllable:` lines), then the screenshot |

## Useful commands

```bash
arch -arm64 swift test --build-system native 2>&1 | grep "Executed"
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS -configuration Debug -derivedDataPath /tmp/idtap-dd build
BIN=/tmp/idtap-dd/Build/Products/Debug/IDTAP-macOS.app/Contents/MacOS/IDTAP-macOS
S=/private/tmp/idtap-lib; mkdir -p $S
IDTAP_DEMO=1 IDTAP_NO_KEYCHAIN=1 IDTAP_LOCAL_LIBRARY_DIR=$S IDTAP_TRANSCRIBE_TEST=take.wav $BIN 2>&1 | grep transcribe:
F=../idtap-fixtures/transcriptions/645ff354deeaf2d1e33b3c44.json            # Babul Mora
IDTAP_NO_KEYCHAIN=1 IDTAP_PIECE=$F IDTAP_SNAPSHOT=/tmp/s.png IDTAP_SNAPSHOT_DELAY=12 $BIN > /tmp/s.log 2>&1
~/idtap-model/.venv/bin/python Tools/model/model_pin.py verify            # model copy matches its pin?
bash scripts/install-app.sh                                               # Release into ~/Applications (quits it)
```

The per-package references are still `Sources/*/HANDOFF.md`.
