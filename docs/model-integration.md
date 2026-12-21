# Model integration: transcribing a recording inside the app (Mac)

Status: first slice, 2026-11-09. Raymond decided that the first in-app transcription runs on the
Mac. Later route for users outside the lab: issue #4 (a Core ML model downloaded on demand).

## What the user sees

The New Transcription sheet (⌥⌘N) has a **Transcribe the recording with the model** box. It
can be ticked once a recording is chosen and the instrument is Vocal (M) or Vocal (F).
File ▸ Transcribe Recording… opens the sheet with the box already ticked. **Sa** can be typed
or left to **Estimate from the recording**.

**Create** runs the model on the recording and shows a phase and progress bar ("Finding Sa",
"Cutting phrases", "Phrase 7 of 25") with **Cancel**. The result is a transcription on this Mac
with the recording attached, and it opens like any other. The run works offline, and nothing is
uploaded.

## Model and place (2026-11-20)

With the box ticked, the sheet has two more choices:

- **Model**: the trajectory model (`rg_world_tx`; Hindustani, writes vowels), or the student
  (HAI-Res/autotranscribe-synth-loss; any tradition, trajectories and syllable starts without text; needs Sa given).
- **Run**: **On this Mac**, or **On the lab server**.
  - On this Mac the trajectory model uses the pinned helper below. The student uses `Tools/model/idtap_student.py`
    with its own home `<model home>/student` (environment, the atsl code at one commit of main, checkpoint and
    thresholds, all checked by sha1). Set it up once with `python3 Tools/model/student_pin.py setup`
    (needs `uv`, `gh` and ssh access to the cluster). It is for solo voice or a vocal stem: no separation on
    the Mac. Measured on an M5 Max: 5 s for 60 s of singing.
  - The lab server is the worker of HAI-Res/idtap-transcribe on `mobile01`. `Tools/model/idtap_submit.py`
    (standard library only, run by `/usr/bin/python3`) copies the recording to the worker's job folder over ssh,
    passes on its events (the same JSON lines, plus the phases `denoise` and `separate`) and fetches the piece.
    It needs `ssh mobile01` to work without a prompt. No retries: an ssh failure ends the run.
  - **The recording has accompaniment** asks the worker to separate the voice first (a denoise pass, then
    BS-Roformer ep 317). The recording is deleted on the worker when the run ends.
  - A lab-server run has no `decoded.json` and no phrase divisions from the student (one phrase).
- **The recording has accompaniment**, on this Mac: `Tools/model/idtap_chain.py` (system Python) runs
  `idtap_separate.py` in `<model home>/separate` (audio-separator on MPS, the same two models as the worker,
  about 1.5 GB), then the chosen model's helper on the stem, and deletes the stem afterwards. Set it up once with
  `python3 Tools/model/separate_pin.py setup` (needs `uv`, `ffmpeg` and ssh access to the cluster).
  Measured on an M5 Max, 60 s of recording: 52 s to separate, then 5 s (student) or 24 s (trajectory model).
  The progress bar counts the separator's steps during the two passes.
- Not yet: a Sa estimate for the student, and runs through swara.studio's job queue (idtap-platform #71).

## How it runs

```
IDTAP.app ──Process──▶ <home>/.venv/bin/python <app>/Resources/model/idtap_transcribe.py …
                         │  imports the pinned copy of the model code in <home>/tree
                         │  (transcribe_stem.phrases / decode_phrase, sing_to_idtap.estimate_sa / build_piece)
                         └▶ stdout: one JSON event per line; writes the Piece JSON to --out
```

- **The Mac's GPU (MPS) since rerank 4 (2026-12-04).** Greedy took about 35 s per 60 s solo vocal on
  either CPU or MPS (about 60% is the two pyin passes). Batched rerank 4 decodes five hypotheses, which the
  GPU handles much better: koyaliya_60s took 61 s on MPS vs about 140 s on CPU (a busy M3 Max), with the
  same notes in all 25 phrases.
  - Peak memory is 1.5–2 GB; MPS also reserves 4.4 GB of GPU memory.
  - If MPS isn't available, the helper says so in a warning event and runs on the CPU.
- **Model home**: `~/idtap-model`, or the `IDTAP_MODEL_HOME` environment variable. It holds:
  - `.venv/`: Python 3.13 with every package locked to an exact version and hash
    (`Tools/model/requirements.txt`, made from `requirements.in`; about 900 MB).
  - `tree/`: the pinned copy of the cluster code (`training/trajectory_transformer`,
    `dataset/synthetic`, `sing_to_idtap.py`).
  - `weights/rg_world_tx_weights.pt` (417 MB).
  - `PINNED.json`: where `tree/` and the weights came from, with sha1s and decoding settings.
- **Everyone in the lab runs the same model.** `Tools/model/PINNED.json` (in the repo, and in
  the app as `Resources/model/PINNED.json`) names a frozen snapshot on the cluster:
  `/data/hai-res/shared/idtap-model/<tree sha1>-<weights sha1>/`, with `tree/`, `weights/` and
  `PINNED.json`. It is read-only, readable by the hai-res group only (whether the weights may be
  redistributed is still open), and never changed once written.
- **First-run setup** is one command, run once on a Mac that can `ssh` to
  `slurm-login.csail.mit.edu` with a key (no `slurm` alias needed): `bash Tools/model/setup.sh`,
  or the copy inside the app, which is the command the app shows when the model is missing.
  - It needs `uv` (`brew install uv`). It makes the venv, then `model_pin.py fetch` copies the
    snapshot the repo pin names and checks every file's sha1 against it. There are no questions.
  - If your CSAIL username differs from the one your ssh config gives that address:
    `IDTAP_SLURM_USER=<csail username> bash …/setup.sh`. `IDTAP_SLURM_HOST` overrides the address.
  - The app doesn't download anything itself.
- **The helper refuses a different model.** If the home's snapshot isn't the one the app was
  built with, transcription stops with "This Mac has model X, but this copy of IDTAP was built
  for Y. Run the setup again" (exit 4).
- **The code is a pinned copy, not a fork.** The helper only calls the repo's functions. It
  doesn't reimplement cutting, decoding or Piece building.
- **Changing the model** (Raymond):
  1. `model_pin.py update` copies the live cluster code into a staging folder and shows the diff
     (files added, removed and changed, with a unified diff of each changed .py, and whether the
     weights changed). It replaces `tree/` and rewrites the home's `PINNED.json` only after you
     confirm it.
  2. `model_pin.py snapshot` freezes the home as a new snapshot on the cluster, checks it file by
     file, and writes `Tools/model/PINNED.json`. Commit that file and rebuild the app; labmates
     then re-run setup.
  - Until step 2, the helper refuses to run, because the home no longer matches the app's pin.
- `model_pin.py verify` checks the home against its pin.

## Decoding settings (pinned in the app)

`TranscriptionSettings.pinned` in the app, sent to the helper as explicit flags on every run:

| Setting | Value | Where it is enforced |
|---|---|---|
| model | `rg_world_tx` | weights sha1 in `PINNED.json` |
| decoding | rerank 4: greedy + 4 samples at T 0.6, one batch, best harmonic fit kept (`--rerank 4`; temperature and batching pinned in the code, checked against `rerank_temp` / `rerank_batch`) | flag |
| phrase cutter | voicing, 50 dB gate | flag; helper asserts `transcribe_stem.V_GATE_DB == 50` |
| overlap past each phrase | 0.5 s | flag |
| octave check | margin 1.25, min 0.1 s, skip cosine | margin as a flag; min and skip are fixed inside `decode_phrase` and covered by its sha1 |
| device | mps (CPU if unavailable) | flag |
| hum filter | auto | flag (`--hum-filter`); `Tools/model/hum_filter.py` |

The helper also checks that the flags it was given match `PINNED.json`'s `settings`. If a
cluster default changes, an app run is unaffected until someone re-pins and reviews the diff.

## Helper contract (`Tools/model/idtap_transcribe.py`)

```
idtap_transcribe.py --audio FILE --out PIECE.json --voice M|F --title T --raga NAME
                    [--tonic HZ] --rerank 4 --cutter voicing --overlap 0.5 --octave-margin 1.25 --hum-filter auto
                    [--device mps] [--home DIR] [--allow-stale-pin]
```

- **stdout**: JSON lines, one event per line, each with an `event` key.
  - `{"event":"start","audio_s":60.0,"model":"rg_world_tx","pin":"<tree sha1 prefix>"}`
  - `{"event":"phase","phase":"load"|"tonic"|"cut"|"decode"}`
  - `{"event":"hum","hz":[58.0,116.0,174.0],"removed_dbfs":-51.7}` (`hz` empty: no hum)
  - `{"event":"tonic","hz":145.6,"estimated":true}`
  - `{"event":"phrases","total":25}`
  - `{"event":"progress","done":7,"total":25}`
  - `{"event":"warning","message":"…"}`
  - `{"event":"done","out":"…","phrases":25,"trajectories":317,"tonic_hz":145.6,"seconds":34.1,"phrase_divisions":[3.76,…]}`
  - `{"event":"error","code":"…","message":"…"}`, then a nonzero exit.
- stderr is free-form log text; the app keeps its tail for error reports.
- **Exit codes**:
  - 0: ok.
  - 2: bad arguments.
  - 3: environment (home, tree or weights missing, or an import failed).
  - 4: stale pin.
  - 5: audio unreadable or no singing found.
  - 6: decoding failed.
- **Output**: Piece JSON from `sing_to_idtap.build_piece`, with `audioID` null and private
  permissions. It has one difference from `sing_to_idtap.py`'s output, on purpose:
  - Each decoded phrase is clipped at its phrase end first. `decode_phrase` leaves that clip
    to its caller, and `build_piece` doesn't do it: there, a phrase's last note runs through
    the pause up to the next phrase, so the pauses vanish.
  - `build_piece` still makes one phrase. The app divides it at `phrase_divisions` with the
    editor's own phrase-division operation, before importing the file.
    - There is a division at each pause: a gap of 0.02 s or more between the padded spans. The
      cutter's splits of a long phrase leave no gap, so they stay together.
    - Each division sits in the middle of its pause, so a phrase starts and ends with silence.
      A sung dot on a division is locked in the editor (as on the web), so dividing where the
      singing starts made the first notes immovable. It is written to `OUT.tmp` and renamed into place, so a cancelled or failed run
  never leaves a half-written file.
- **Cancel and quit** (`helper_guard.py`): each helper leads its own process group, so what it starts (`afconvert`,
  `singer_preset.py`) is in the group too. Cancel, closing the piece and quitting send SIGTERM to the group, and the app
  sends SIGKILL 3 s later if the helper is still running: a Python signal handler waits while the helper is in a long C
  call. If the app goes away without telling the helper (a crash or force quit), a small shell watcher in the group
  notices within a second and stops the group the same way.

## Hum (`hum_filter.py`)

Steady hum (mains, a fridge, a fan) breaks transcription. The phrase cutter decides where someone
sings from pyin voicing and a gate 50 dB below the loud level. Hum 30 dB down passes both, so
pauses count as singing, phrases are not cut, and the model writes notes for the hum.

Example: "100 Memorial Dr 120", with a 58 Hz hum at −46 dBFS. Before the filter, almost the whole
38 s was cut as singing, with a held Sa before most phrases. After it, 8 phrases at the real
pauses and no stray notes.

- **Detection.** The quietest 15% of 50 ms frames show the hum as a narrow peak (12 dB above its
  neighbourhood, 40–130 Hz); its harmonics up to 500 Hz are included when they stand 6 dB out.
- **Removal.** Each is removed with a 2 Hz wide zero-phase notch, before Sa, cutting and
  decoding.
- **Without hum** the audio is untouched. The Koyaliya take's output is identical with the filter
  on.
- **Tests:** `Tools/model/test_hum_filter.py`.
- **Note:** this is app-side preprocessing; the evals and `sing_to_idtap.py` don't use it. The
  real fix is a cutter that ignores steady noise, which is a shared-code question for the model
  sessions.

## Errors the user can see

| Case | What the app says |
|---|---|
| no `<home>/.venv/bin/python` | "The transcription model isn't set up on this Mac. Choose File > Set Up Models… to install it." and a Set Up Models… button |
| tree or weights missing (code 3) | the helper's message, which names File > Set Up Models… |
| stale pin (code 4) | which files differ from the pin, or that the Mac has a different model snapshot from the app's; reinstall it in Set Up Models |
| no singing found, or Sa can't be estimated (code 5) | "Couldn't find enough singing to estimate Sa. Type Sa and try again." |
| anything else | the helper's message and the last lines of its log |

## Later

- **Speed**: run pyin once and share it between the Sa estimate and the voicing cutter (about
  10 s per minute of audio). This is a change to shared `transcribe_stem.py` code and isn't
  assigned yet.
- **Region re-transcription**: re-run a selected span and merge it into the open piece as one
  undoable edit.
- **Packaging**: bundle the venv, or move to Core ML so there's no Python to install. That
  needs the CQT front end, decoder, grammar mask, pyin cutter and octave check in Swift,
  checked against the Python output on the dev clips.

## The voice of the recording (Klatt voice presets)

The vocal synth is IDTAP's Klatt voice (the Rust crate HAI-Res/idtap-klatt, shared with the web app and the
Python client; see `Sources/IDTAPAudio/HANDOFF.md`, Voice). One generic voice sings every piece. A **voice preset** from Jon Myers' two-pass Klatt
predictor (HAI-Res/autotranscribe-synth-loss, `docs/VOICE_PRESET.md`) moves it toward the singer
on a recording, with four numbers:

- **open phase:** 0.7 by default;
- **tilt:** dB at 3 kHz, 0 by default;
- **tract scale:** multiplies F1–F6;
- **bandwidth scale:** multiplies B1–B3.

- **Engine.** `AudioEngine.setVoice(track:_:)` and `VocalVoice`; the preset goes to the voice as the track's
  `voice` and the track's rows are rebuilt.
  - Each parameter's effect matches atsl's own render (`klatt_kernel_v4`, the kernel the voice now is) to
    within the test tolerances (`VocalVoiceTests`).
- **Making a preset.** Recording ▸ **Make Voice** in the inspector. It runs
  `Tools/model/idtap_voice_preset.py` with the pinned atsl copy in `<home>/atsl`:
  - the code is `git archive` of `e8c1f59`, its environment comes from atsl's `uv.lock`, and the
    tied two-pass checkpoint (run 2951084, sha1 `16231602…`) is pinned in `ATSL_PINNED.json`;
  - check it with `Tools/model/atsl_pin.py verify`; `update` shows changes first;
  - hum is removed first (`hum_filter.py`), then atsl's `scripts/singer_preset.py` runs on the
    result: 4 s chunks that are at least half sung, at least two, up to 256;
  - it needs about 8 s of singing and takes a few seconds;
  - recordings libsndfile can't read (m4a) are decoded by macOS's `afconvert` first.
- **Where it's kept.** The preset JSON is stored beside the recording, as
  `Recordings/<recording>.voice.json`. It includes `made_by`: the atsl commit, the checkpoint
  sha1 and the hum removed.
- **Singers (pooled voices).** A transcription's **Singer**, its `soloist`, set in the Recording
  section, groups the transcriptions on this Mac.
  - With a singer, Make Voice pools the recordings of every transcription labelled with that
    singer, plus this one, into one voice. Each recording gets its own hum filter, then
    `singer_preset.py` runs with several `--audio`.
  - The voice is kept as `Voices/<singer>.voice.json`, and every transcription of that singer
    plays in it.
  - Why: the "traj · synth voice" session measured Raymond's three 40 s takes from the same room.
    Each take alone gives 9–13 chunks, and per-take tilt ranges 2.2–7.0 dB, more than the spread
    between archive singers. Pooled, it's 34 chunks: open 0.72, tilt 5.3 dB, tract ×1.10,
    bandwidth ×0.90.
  - Under 30 chunks (about 2 minutes of singing), the app says tilt and bandwidth are rough.
  - Pooling is right for one singer in one room and mic chain. Pooling different chains averages
    them (atsl `TWO_PASS.md` §5).
- **Locations (recording chains).** A recording's **Location** (room, mic or source) is kept with
  the recording in `Recordings/.locations.json`.
  - It's not `Piece.location`, which defaults to "Santa Cruz" on the web.
  - Tilt and tract scale follow the recording chain rather than the singer (atsl `TWO_PASS.md`
    §5; an AIR broadcast read 13.6 dB tilt against 4–6 dB for the same singer's archive
    recordings).
  - With a location, Make Voice also pools the singer's recordings at that location into
    `Voices/<singer> @ <location>.voice.json`. If those are the same recordings as the singer's,
    it copies the singer's voice instead of running again.
  - The voice played is open phase and bandwidth from the singer (all locations), and tilt and
    tract scale from the singer at this location. Without a singer, it's everyone's recordings
    at the location.
  - In the check, Memorial Dr ×3 plus Archive ×1: open phase and bandwidth pool all 4, tilt and
    tract equal the 3 Memorial Dr takes' exactly, and the Archive take gets its own tilt and
    tract.
- **Using it.** **Voice of <singer> · <location>** or **Voice of the Recording** switches the vocal tracks between the preset and
  IDTAP's default voice, and you can switch while it plays to compare.
  - All four fields are used (atsl `trust="recording"`), which is right for playing against the
    recording the preset came from.
- **What to expect.**
  - In the "traj · synth voice" session's tests, the per-recording preset did not improve
    synthesis-vs-recording ranking over the default voice (log-mel distance to the stem dropped
    on 93% of clips; spectral convergence and low-band cosine did not change). Judge it by ear.
  - All its presets came from separated archive stems. Home recordings and hum are untested,
    and tilt and tract scale follow the recording chain.
- **Not bundled.** The checkpoint is Jon's file and stays in the model home. It is never
  committed or put in the app (pending Raymond and Jon).
- **Later.** Pass 2, the 70 controls every 10 ms, for per-frame vowels and loudness.

## Training pairs: the model's original output is kept

Goal 3 of the model work: fine-tune on Raymond's edits of model transcriptions. A model's original
output can only be saved when the model runs, so every Transcribe Recording… now keeps it. The
app looks the same.

- **Where:** `Local Transcriptions/Model Outputs/<run id>/` (`ModelOutputStore.swift`). Each
  folder holds three files, written once and made read-only:
  - `model_output.json`: the piece as the app imported it, after the phrase division and the
    swara.studio link. This is where the edits start.
  - `decoded.json`: the model's own tokens per phrase, as `decode_phrase` returns them, before
    `clip_to_span` and `build_piece` (helper `--decoded-out`). It also carries tonic, settings and
    hashes.
  - `provenance.json`:
    - run id and time, and the app commit (`Resources/app_commit.txt`, written at build time;
      `-dirty` if the tree had changes);
    - model, weights sha1, pinned tree sha1 and copy date, and the decoding settings (rerank,
      cutter, overlap, octave check, hum filter);
    - Sa and whether it was estimated, hum removed, phrase divisions;
    - the audio: name, sha1, bytes, length, source (this Mac or swara.studio) and `audio_id`;
    - the transcription file it became, and that file's sha1 at import.
- **Index:** `Model Outputs/index.jsonl` gets one line per run. `.model_outputs.json` maps a
  transcription file to its run.
- **The edited half** is the transcription file as last saved. A sha1 different from the one at
  import means it was edited.
- **Collecting:**
  - `python3 Tools/model/model_pairs.py list` shows each run, whether it has been edited, and
    whether its audio was found. Audio comes from `Recordings/`, the media cache for
    swara.studio recordings, or the path at transcription.
  - `export --out DIR [--all]` writes one folder per pair (`audio.*`, `model_output.json`,
    `decoded.json`, `edited.json`, `provenance.json`) plus `pairs.jsonl`.
- **Not covered:** transcriptions made before this, unless regenerated with the same pin (not
  done). When region re-transcription lands, record which spans were model-made and which were
  hand-edited.
- **Eval hygiene:** each pair records its audio sha1 and swara.studio id, so these recordings can
  be kept out of eval sets.

## Several transcriptions in one file: model and hand tracks (#17)

A transcription file can hold the model's transcription and a hand transcription of the same
recording as separate tracks; the format always allowed it, and the editor's Track picker and the
Mix panel's Show/Sonify already handle it.

- **Edit Transcription ▸ Add Empty Track** adds a track (one silence over the piece) with track 1's
  instrument, titled with the signed-in name, and switches the Track picker to it.
- **Edit Transcription ▸ Transcribe into New Track…** runs the pinned model on the transcription's
  whole recording (a file on this Mac or the swara.studio recording; not for excerpts), with the
  transcription's own Sa and raga, divides it at its pauses and adds it as a track titled
  "Model". Both are one undoable edit (`Piece.addTrack`, `DocumentSession.addModelTrack`).
- **Training pairs follow the track.** The run's provenance has `"kind": "track"` and `"track"`,
  and `imported_track.json` holds the track as added; `model_pairs.py` calls it edited once the
  saved file's track differs. Any other track with sung notes that didn't come from the model is
  a hand transcription of the same audio, exported as an *independent* pair (`kinds` in
  pairs.jsonl: `edit`, `independent`). Runs on swara.studio transcriptions are listed but not
  exported yet.
- Drawing the tracks you aren't editing faded, and only the edited one taking clicks and drags,
  is #17 step 5, on the UI/UX session's branch.

## Lyrics and sung syllables (2026-11-23)

- **Lyrics.** With a language (the sheet's tradition: `hin`, `yue-jyutping`, `kmr-script_latin`), a student run
  ends with `Tools/model/lyrics.py` (a copy of HAI-Res/idtap-transcribe `idtap_transcribe/lyrics.py`): Whisper
  large-v3 hears the words from the voice, MMS places each character (CTC forced alignment), and the syllable tier is
  rebuilt from them, each syllable on the nearest trajectory start. Hindi and Cantonese; Kurmanji keeps the
  student's own text. On this Mac the two models (about 7 GB) download on first use; the lab-server worker has
  them. A failure keeps the student's tier and is reported in the `done` event (`lyrics`).
- **Display.** Syllable starts are bars on the curve; text under the bar, in a line along the bottom, or both.
  A phrase with a tier does not also draw the older per-trajectory vowel and consonant labels.
- **Voice.** `VocalTrackBuilder` (IDTAPCore) gives each sung trajectory its vowel, onset and coda consonants and
  the syllable it belongs to (pack keys and timing); the Klatt voice's front end (idtap-klatt `src/sing`) sings
  them, with the measured finals where the pack has recipes (Cantonese). `swift build -c release --product
  IDTAPRender` and `Tools/synth-compare` score a render against the separated recording.

## Set Up Models (2026-11-24)

File > Set Up Models… installs what transcription on this Mac needs, with no Terminal, no cluster access and
nothing preinstalled. Code: `Apps/IDTAP/Document/ModelInstaller.swift`, `Apps/IDTAP/Views/ModelSetupView.swift`,
`Tools/model/model_install.py`.

| piece | where it comes from | size |
|---|---|---|
| Syllable proposer-refiner distilled model (`student` in code) | the lab's pack | 31 MB download, about 1.1 GB installed |
| Hindustani LM-RL model (`rg_world_tx` in code) | the lab's pack | 388 MB download |
| Voice presets | the lab's pack | 52 MB download |
| Voice separation | audio-separator's public model hosts, checked against `separate_pin.FILES` | about 1.5 GB |
| Words (lyrics) | Hugging Face (Whisper large-v3, MMS), into its usual cache | about 7 GB |

The lab's pack is made by `Tools/model/make_pack.py` from a verified model home (a manifest and one archive per
piece, each named by its hash). The app gets it from swara.studio with the signed-in session
(`GET /models/manifest`, `GET /models/file/<name>`; idtap-platform `server/modelRoutes.ts`, on when the server's
`IDTAP_MODELS_DIR` points at the pack), or from a folder on disk ("Install from Folder…"). Downloads resume, wait in
`~/Library/Caches/studio.swara.idtap/model-pack`, and are deleted once installed.

Each piece is installed by `model_install.py` (check the archive's SHA-256, unpack, build the Python environment,
verify against the pin), run as `uv run --no-project --python 3.12`. uv is inside a released app
(`Resources/bin/uv`: `scripts/fetch-uv.sh` fetches the pinned version, the build signs it like the app); a
development build without it uses a uv on the Mac. uv brings its own Python, so the Xcode command line tools are
not needed; the helpers that used `/usr/bin/python3` now run with one of the installed environments.

A new pack (a new student, say) means: `make_pack.py`, copy the folder to the server, point `IDTAP_MODELS_DIR` at
it. The app's pins (`student_pin.py` and the others) must match the pack, as the installer verifies against them.

## Render Edits (2026-12-21)

Edit Transcription ▸ Render Edits… rebuilds the recording so it follows the track as edited. Requested by
Raymond through model · autotune. The quick version runs their renderer; a native one (WORLD in IDTAPDSP)
comes later with the no-Python work.

- **When it's offered:** a transcription on this Mac, with a recording, while editing a track the model
  transcribed. Its original output is kept in `Model Outputs/<run>/model_output.json` (the file's run for
  track 0, or the track's own run for Transcribe into New Track…).
- **What happens** (`Apps/IDTAP/Document/EditRenderer.swift`, `Views/RenderEditsSheet.swift`):
  1. The transcription is saved.
  2. IDTAPCore `RenderEditsContours` writes the contour file ("render_edits_contours/1"): the model's
     output (track 0 of model_output.json) and the edited track, 5 ms frames in cents against the model
     output's Sa, plus each trajectory's span and pitches. It follows the renderer's own reference export
     exactly, so the renderer needs no idtap package.
  3. The recording is converted to 16-bit mono 44.1 kHz WAV.
  4. `Tools/model/render_edits.py` (model · autotune's, copied unchanged, VERSION "render_edits 2026-12-20")
     runs with the model `.venv`'s Python. It rebuilds the take with WORLD: unedited stretches as sung; in
     edited trajectories the slow pitch follows the line and the singer's fast motion rides on top;
     timing edits apply when the track has the same trajectories in the same order; a note made silent
     is muted.
  5. The result becomes a new transcription "<title> (edited audio)" (the edited piece with the rendered
     recording), opened side by side with **Open Side by Side**. The contour file, report.json,
     edited.wav and render.json (what was used) stay in `Local Transcriptions/Rendered Edits/<stamp>/`.
- **WORLD (pyworld)** has no macOS wheel for Python 3.13, so it is compiled on first use, which needs Xcode
  or its command line tools. It goes into `<model home>/render-lib` (`uv pip install --target`, locked in
  `Tools/model/requirements-render.txt` with setuptools 80, because pyworld 0.3.5 imports pkg_resources).
  Only the renderer reads that folder, so the shared `.venv` stays as its lock says.
- **Check:** `IDTAP_RENDER_TEST=<runs/autotune folder>` with `IDTAP_DEMO=1` and `IDTAP_LOCAL_LIBRARY_DIR`
  runs autotune's two acceptance cases through the menu's sheet. Raymond's Dec 13 edit: trajectories
  79–83 reshaped, timing applied, edited notes within 1.4 c. The scripted demo: 4.6 c. For both, the
  contours, report and audio must match the references. Core tests (`RenderEditsContoursTests`) compare
  the export with the Python one when those files are on the Mac.
