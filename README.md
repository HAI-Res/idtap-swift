# idtap-swift

Native macOS editor and iPad player for [IDTAP](https://swara.studio), the Interactive
Digital Transcription and Analysis Platform for Hindustani music.

## Download for macOS

**[Download the latest release](https://github.com/HAI-Res/idtap-swift/releases/latest)**
(`IDTAP-macOS.zip`). Open the zip and drag **IDTAP.app** into **Applications**. It needs macOS 15
or later. The app is signed with a Developer ID and notarized by Apple, so it opens without a
Gatekeeper warning.

- The repository is private, so the link works only when you are signed in to GitHub with
  access to HAI-Res/idtap-swift.
- To update, download the newest release and replace the app.
- If the link shows no release yet, build the app from source as below.
- How releases are made: [docs/RELEASING.md](docs/RELEASING.md).

## Build from source and install (macOS)

The alternative to the download, and what to use for a branch or a change of your own: build
the app from this repository once, and a script installs it as an ordinary app in
`~/Applications`. It takes about five minutes the first time.

### 1. What you need

- **macOS 15 or later.**
- **Xcode 26 or later** from the Mac App Store. Open it once afterwards and let it finish
  installing its components, then accept the license in Terminal:
  ```bash
  sudo xcodebuild -license accept
  ```
- **XcodeGen**, which generates the Xcode project. With [Homebrew](https://brew.sh):
  ```bash
  brew install xcodegen
  ```
- **Access to this repository** (it is private to HAI-Res). Cloning over ssh needs an ssh key
  added to your GitHub account; cloning over https asks for a GitHub token.

### 2. Get the code

```bash
git clone git@github.com:HAI-Res/idtap-swift.git ~/idtap-swift
cd ~/idtap-swift
```

This gets `main`, which has the app and the model setup.

### 3. Build and install

```bash
bash scripts/install-app.sh
```

It builds the app (Release) and installs it as **`~/Applications/IDTAP.app`**; it ends by
printing the commit it installed. Open it from Spotlight (⌘Space, "IDTAP"), Launchpad, or
Finder, and drag it to the Dock if you like.

### 4. Set up the transcription model (optional, lab members)

File ▸ Transcribe Recording… runs the trajectory model on your Mac. The model comes from the
CSAIL cluster, so you need:

- **ssh access to `slurm-login.csail.mit.edu` with a key**: `ssh slurm-login.csail.mit.edu`
  (or `ssh <csail username>@slurm-login.csail.mit.edu`) must log in without asking for a
  password;
- **uv**: `brew install uv`;
- about **1.3 GB** of disk.

Then, once:

```bash
bash Tools/model/setup.sh
# if your CSAIL username differs from your Mac's:
IDTAP_SLURM_USER=<csail username> bash Tools/model/setup.sh
```

It makes a Python environment in `~/idtap-model` and copies the model this version of the repo
names (`Tools/model/PINNED.json`: a frozen snapshot on the cluster), checking every file. So
everyone on the same commit transcribes with exactly the same model and settings. It takes a few
minutes, mostly the 417 MB of weights. Details: `docs/model-integration.md`.

### 5. Update to a newer version

Save your work and quit IDTAP, then:

```bash
cd ~/idtap-swift
git pull
bash scripts/install-app.sh
bash Tools/model/setup.sh      # only if you set up the model; quick when the model hasn't changed
```

Each install **replaces** the previous app; there is only ever one copy. Your settings, sign-in,
recent pieces, unsaved-edit drafts and transcription files on this Mac live outside the app and
are kept. (If IDTAP is still running, the script asks it to quit first, as ⌘Q does, so you get
the unsaved-changes prompt; if you cancel, the script stops and installs nothing. The first time,
macOS may ask whether Terminal may control IDTAP.)

### Trouble?

| Problem | Fix |
| --- | --- |
| `xcodegen: command not found` | `brew install xcodegen` |
| `xcode-select: error: tool 'xcodebuild' requires Xcode` | `sudo xcode-select -s /Applications/Xcode.app` |
| Build stops asking you to agree to the Xcode license | `sudo xcodebuild -license accept` |
| `Permission denied (publickey)` on clone | Add an ssh key to GitHub, or clone with `https://github.com/HAI-Res/idtap-swift.git` |
| Transcribe says the model isn't set up | Run step 4 |
| Transcribe says "This Mac has model X, but this copy of IDTAP was built for Y" | The repo moved to a new model: `bash Tools/model/setup.sh` |
| `Permission denied (publickey)` or a password prompt in `setup.sh` | Set up an ssh key for `slurm-login.csail.mit.edu`; check that `ssh <csail username>@slurm-login.csail.mit.edu` logs in without a password |
| `setup.sh` says it needs uv | `brew install uv` |
| `Build failed` | The script prints the errors and the path of the full log; make sure Xcode is up to date and `git pull` again |

## Using the app

- **Sign in** (File ▸ Sign In…) with your swara.studio account in the browser window that opens.
  The library then lists your transcriptions and those shared with you.
- **Library**: click a column header to sort (Title, Raga, Artist, Owner, Length, Created,
  Modified…). The search box looks through every column; turn on **.\*** for a regular
  expression (`^SIP`, `^(yaman|puriya)$`). Click a row to highlight it, double-click or Return
  to open it (⌘ for a new window), right-click for more, including **Delete**; ⌫ deletes the
  highlighted row, after asking.
- **New transcription**: the library's **New Transcription…** button (File ▸ New
  Transcription…, ⌥⌘N) asks for a title, raga, instrument, Sa and either a length or a
  recording from your Mac, and opens it, empty, ready to draw. It is saved on this Mac; add or
  replace its recording later with the inspector's **Recording** section (File ▸ Add
  Recording…). **From swara.studio…** uses a recording already on swara.studio instead (signed
  in): the transcription names it and opens with the server's recording and spectrogram.
- **Transcribe a recording with the model** (File ▸ Transcribe Recording…, ⌥⇧⌘N, or the
  New Transcription sheet's box, for Vocal (M)/(F)): the trajectory model (`rg_world_tx`)
  transcribes your recording on this Mac, about half a minute per minute of singing, and opens
  the result with the recording attached. One-time setup: step 4 above. See
  `docs/model-integration.md`.
- **On this Mac** (the library's second tab): transcription files kept on your Mac, edited
  offline. Import JSON files with File ▸ Import Transcription… (⇧⌘I) or by dropping them on the
  library; ⌘S saves back to the file; a recording on this Mac gets its spectrogram and pitch
  trace made on this Mac (a few seconds, once); right-click ▸ **Upload to swara.studio…** makes a new
  private online copy. The folder is
  `~/Library/Application Support/studio.swara.idtap/Local Transcriptions/`.
- **Look**: one look, modelled on Logic Pro, in Dark, Light or Match System (Settings ▸ Mode).
  (The separate swara.studio look was merged into it, #23.)
- **Control bar** (across the top): inspector and panel buttons (Mix, Display,
  Tuning, Syllables, Labels, Meter, Assemblages; … for Analyze, Share, Download), the transport (back /
  forward 15 s, stop, play, loop), the **position display** (time, cycle · beat and tempo inside
  a meter, raga and Sa, speed; click the time to jump to one, Sa to change it, the speed for a
  menu, the thin line under it to seek), metronome, volume and Save.
- **Syllables panel** (the speech-bubble button, or **Edit Syllable…** in a note's menu): sung
  text on a vocal track, in the piece's tradition (Hindustani, Cantonese or Kurmanji; set it in
  Edit Transcription ▸ Edit Tradition…). Click the first note of a syllable, shift-click its
  last, then type the syllable and press Return (`xwe`; `bā` or `बा`; `sik6`), or pick its onset,
  vowel and ending (and tone). Return also selects the next notes. **Start ◂ / ▸** moves where a
  syllable starts, **Merge** joins it to the one before. Every change undoes with ⌘Z.
- **Editor bar** (above the timeline, modelled on Logic Pro's): what is selected, **Edit /
  Functions / View** menus, the tools (⌘1–⌘5; named when the window is wide enough), the draw shape while drawing, **Snap** (Sargam,
  Meter Pulse, both, or off), **Drag** (Joined: a dot where two trajectories meet moves both;
  Detached: only the selected one), and pitch and time zoom sliders.
- **Editor**: tools ⌘1–⌘5 (Select, Draw, Phrases, Meter, Chikari); drag along the ruler to set the loop, and with the loop on Play starts at its start; Space plays;
  ⌘Z undoes; ⌘S saves. Rest the pointer on anything for a tooltip saying what it does; the
  inspector's **Keys & Mouse** section lists every shortcut. Vibrato and slope values can be
  typed, or scrolled over (Shift: ×10).
- **Windows**: each piece can open in its own window (⌘-double-click in the library, or
  right-click ▸ Open in New Window), like Logic; File ▸ New Window (⌘N) opens another library. Back / Forward (⌘[ ⌘]) move between the library and pieces.
- **Settings** (⌘, or the gear): overview strip or scroll bar for moving through time, mouse
  wheel and trackpad scrolling, and **Reverse scroll and zoom direction**.

## For developers

**Status:** the macOS app opens, plays and edits transcriptions from swara.studio or from local
files: sign-in client, model port with contract conformance, single-clock C++ audio engine
(sitar, chikari, sarangi, vocal, metronome, tuning drones, time-stretch), motion-free
Metal/CoreGraphics timeline.

- `PLAN.md` — the engineering plan and the rules every contributor follows.
- `HANDOFF.md` — where things stand right now (kept current at every checkpoint).
- `docs/briefs/` — per-package briefs for the parallel workers.
- `Package.swift` — `IDTAPScore`, `IDTAPCore`, `IDTAPDSP` (C++ behind a C ABI),
  `IDTAPAudio`, `IDTAPCanvas`, `IDTAPAPI`, plus `IDTAPAPISmoke` (manual server smoke).
- `Apps/` — the SwiftUI app (xcodegen `project.yml`; run `xcodegen generate` in `Apps/`).

```bash
scripts/build-klatt.sh                                                 # once: the Klatt voice (Rust, HAI-Res/idtap-klatt) into vendor/
swift build && swift test                                              # 600+ tests
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test     # with golden fixtures
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS build   # the app (Debug)
bash scripts/install-app.sh                                            # Release, into ~/Applications
bash scripts/pull-fixtures.sh                                          # real data (needs ssh)
```

If your shell runs under Rosetta on Apple silicon, run the tests as
`arch -arm64 swift test --build-system native`.

Shell verification of the built app uses environment variables (AppKit swallows some argv
combinations): `IDTAP_DEMO=1 IDTAP_PLAY=1 IDTAP_EXIT_AFTER=6`, `IDTAP_PIECE=<json>`,
`IDTAP_RECORDING=<audio file>`, `IDTAP_SPEED=0.5`, `IDTAP_RENDER=out.wav`, and scripted UI
checks such as `IDTAP_NAV_TEST=1`, `IDTAP_MULTIWINDOW_TEST=1`, `IDTAP_LIBRARY_TEST=1`,
`IDTAP_LIBRARY_DELETE_TEST=1` and `IDTAP_NUMBER_TEST=<json>` (each documented where it is
handled in `Apps/IDTAP/IDTAPApp.swift`). Add `IDTAP_NO_KEYCHAIN=1` so a scripted run never
stops at a keychain prompt. Run the binary directly with output redirected to a file.

Requires Xcode 26 / Swift 6.3 on macOS 15+. Targets macOS 15 and iPadOS 18 (the iOS platform
must be installed in Xcode to build the iPad target).

Third-party: Signalsmith Stretch and Signalsmith Linear (MIT), vendored under
`Sources/IDTAPDSP/src/stretch` with licenses in `Sources/IDTAPDSP/licenses`.
