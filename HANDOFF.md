# HANDOFF — idtap-swift

Updated: 2026-10-26 overnight (single session, Jon asleep). Earlier states of this file are in
git history; the 2026-09-08/09 audit record is `docs/reviews/2026-09-08-audit.md`.

## State of main

- `swift test`: **599 tests, 0 failures, 2 skipped** (the drawing benchmarks). With
  `IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1` the contract fixtures pass too.
- macOS app builds with Xcode 27.1 (`cd Apps && xcodegen generate && xcodebuild -scheme
  IDTAP-macOS build`). `bash scripts/typecheck-ios.sh` is clean against the iOS 27.1 SDK.
- `vibrato-v2` (PROP-6, contract 0.2.0) is merged (PR #1). The four `pkg/*` worktrees under
  `../idtap-swift-wt/` were fully merged and have been removed; their branches remain.
- Paths moved with the folder: everything defaults to `~/Documents/2026/MIT/projects/idtap/`
  (contract at `../idtap-contract`, fixtures at `../idtap-fixtures`).

## Real data, for the first time

- `../idtap-fixtures/transcriptions/` holds 15 real pieces (copied from
  `autotranscribe-synth-loss/data/pieces_cache`) and `ragas/` their DB rule sets (public
  `/getRaagRule`). `RealTranscriptionTests` runs on all 15: each decodes, builds a score and a
  display, and round-trips. `scripts/pull-fixtures.sh` was not needed (it waits on a
  1Password Touch ID prompt, so it cannot run unattended).
- `IDTAP_PIECE=<real piece json>` now passes the piece's `audioID` and raga name to the normal
  open path, so the app downloads the recording, spectrogram and melograph and the DB rules
  without signing in (those routes are public). `IDTAP_NO_MEDIA=1` skips the media.
- All 15 open, load media and reach Ready in the app.

## Side by side with the web

A local, read-only harness runs the web editor on the same pieces:
`node scripts/web-harness.mjs ../idtap-vibfix/dist 8765` serves a built frontend (that dist is
from 2026-09-16), fakes a signed-in session (`/session/me`, `userID` cookie), answers
`getOneTranscription` from the fixtures, forwards every other GET to swara.studio and refuses
every other write (403). `bash scripts/webshot.sh "/editor?id=<id>" out.png` screenshots it
with headless Chrome at the app's window size.

Fixed to match the web (commit 5108406 and 03c09a7):
- Opening view: 20 s wide; pitch limits Sa−1.1…Sa+2.1 oct shown at 2× (1.6 oct), centred on
  what is sung in the first 20 s. Was 30 s and three octaves, which piled the axis labels up.
- Time axis: the phrase row (tan band, "Phrase N", divisions in the track colour) and ticks
  at least 40 px apart (1 s at the default zoom; was 5 s).
- Phrase divisions: solid 2 px, 4 px at a section, in the track colour, none at t = 0.
- Pitch axis: tan, with octave dots (Ṇ, Ṗ, Ṡ…).
- Spectrogram off and Sargam Magnet on at open, as the web.
- Shape tiles follow `possibleTrajs`: vocal/sarangi/bansuri/violin get 0–6 + vibrato, not
  the krintin family.

Still different, on purpose or not yet looked at:
- The 1-second block playhead (dark band at the playhead's second) is ours, for the motion
  rule. The web has a thin moving line.
- The overview strip under the plot is ours; the web has none.
- Mode tiles have C (chikari) as well as T S P M R.
- Syllable labels look bold in the web and regular in some places here (not checked).
- Label overprinting ("rāR", "Sbua") happens in the web too; same placement rules.

## Fixed tonight (besides the web parity)

1. **Main-thread freeze on the keychain** (5108406). Every request read the token from the
   keychain; a rebuilt binary is a new app to the keychain, so the read blocked on an access
   prompt and the app hung at "opening…". `KeychainTokenStore` now reads once per account.
   `IDTAP_NO_KEYCHAIN=1` keeps scripted runs off the keychain.
2. **Snapshots lied about the spectrogram** (5108406). `cacheDisplay` paints a CAMetalLayer
   black. `TimelineView.snapshotImage()` renders the Metal pass offscreen and the snapshot
   pastes it in, so `IDTAP_SNAPSHOT` now shows what the screen shows.
3. **Text fields lost Cut/Copy/Paste/Select All, and ⌘Z undid the transcription** (4cb6d56).
   The menu replaced the system Edit items with transcription ones. Every editor command that
   shares a key with text editing now routes through `TextFocus`.
4. **An edit during playback cut the sounding note with a click** (d92275a). The engine reset
   every voice on each score swap. Voices now carry across a swap when the track shape is
   unchanged; the string rings on and retunes. Tests fail on the old engine, pass now; a swap
   mid-playback allocates nothing.
5. **DB raga rules replaced a piece's stored rule set** (03c09a7): the RAGA-4 Yaman bug the
   web fixed on 2026-09-22, also present here. A stored rule set now wins.
6. **Four of the fifteen real pieces could not be saved** (7218214). Save refused on any
   `validate()` problem, and real documents carry things the web lives with (extra section
   categorisation rows, legacy section flags on track 0 only, group ids naming no group).
   Those two checks are gone, and Save now refuses only problems an edit introduced.

## For Jon (morning)

- **The web's Yaman fix was never pushed.** `7b510d2e fix(editor): never let the DB raga rule
  set overwrite a piece's own…` exists only locally on `fix/raga-ruleset-overwrite` in
  `../idtap-platform` (1 ahead, 2 behind origin/main, no PR). Unless production fixed it some
  other way, swara.studio still cannot open saved Yaman pieces.
- **Web bug, not filed:** every web save of a multi-track piece appends `tracks − 1` empty
  rows to `sectionCatGrid` (piece.ts constructor, the `for (let i = 1; …)` push after a given
  grid). The Swift port copies it on purpose (Core HANDOFF divergence 5) so a re-save writes
  what the web would; the real-data test normalises it.
- **The web editor hangs on two of the fifteen real pieces**: "Z.M Dagar Puriya Taalim"
  (662312ed57d58f0229e7d4ba) and "Dagar Brother Senior Todi Alap (vocal)"
  (68419d296a25a698220a2ff4). In both the main thread stops answering right after
  `/getRaagRule` returns, before any spectrogram request, and stays blocked (no JS exception;
  the debugger cannot pause it, so it may be layout rather than script). Cause unknown: Todi
  has a Pa, so "Puriya has no Pa" is ruled out; both have one very long phrase (857 s, 2642 s)
  but so does Tansen Pandey (4990 s), which opens. Seen only in headless Chrome through the
  harness, against the 2026-09-16 build; worth trying in a real browser. Repro: start the
  harness, open `/editor?id=<id>`. The Swift app opens and plays both.
- **Needs a person at the Mac:** sign in (`swift run IDTAPAPISmoke --signin` or the app's
  button) so the library and Save can be tried against swara.studio; nothing has written to
  the real server yet. Then run `IDTAP_KEY_TEST=1` with the app frontmost: its control line
  (Space plays when no field is focused) needs the menu bar, which a locked screen withholds.
- **Listen:** an edit during playback (drag a dot while it plays) should no longer click.
- A bug bash on a real piece is still the best next step: tests and screenshots cannot see
  interaction bugs.

## Useful commands

```bash
swift build && swift test 2>&1 | grep -A1 "Test Suite 'All tests'" | grep Executed
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS -configuration Debug -derivedDataPath /tmp/idtap-dd build
BIN=/tmp/idtap-dd/Build/Products/Debug/IDTAP-macOS.app/Contents/MacOS/IDTAP-macOS
F=../idtap-fixtures/transcriptions/645ff354deeaf2d1e33b3c44.json            # Babul Mora
IDTAP_NO_KEYCHAIN=1 IDTAP_PIECE=$F IDTAP_SNAPSHOT=/tmp/s.png IDTAP_SNAPSHOT_DELAY=12 $BIN > /tmp/s.log 2>&1
IDTAP_NO_KEYCHAIN=1 IDTAP_PIECE=../idtap-contract/fixtures/piece/hygiene-unicode-title.json IDTAP_EDIT_TEST=1 IDTAP_EXIT_AFTER=2 $BIN > /tmp/e.log 2>&1
```

Run the binary directly with output redirected (AppKit swallows some argv; controls are env
vars). The engine, canvas, core and API package HANDOFFs under `Sources/*/HANDOFF.md` are
still the per-package references.
