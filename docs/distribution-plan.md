# Distribution plan: model transcription on any user's Mac

Status: plan only, 2026-11-10. Owner: the "app · distribution" session. Goal 2 in
make Transcribe Recording… work for any user, not only on Raymond's Mac. Jon's chosen route for
users outside the lab is issue #4 (Core ML, downloaded on demand).
How it works today: `docs/model-integration.md`.

## Done first: the lab, over ssh (2026-11-10)

Raymond's first target is narrower: labmates who can install the app and reach slurm. That
works now on `main` (merged at e8b185a; follow README steps 1–4), with no signing, no Developer ID and nothing from Jon:

- **A frozen snapshot** of the pinned model is on the cluster at
  `/data/hai-res/shared/idtap-model/64aaa9447958-1c417e2031c5/` (read-only, readable by the
  hai-res group only). `Tools/model/PINNED.json` in the repo names it.
- **`setup.sh` fetches that snapshot** by the full address `slurm-login.csail.mit.edu`, checks
  every sha1, and asks nothing. `IDTAP_SLURM_USER` covers a different CSAIL username.
- **The helper refuses to run a different snapshot from the app's**, so the lab can't drift apart.
- **Checked:** a fresh model home, set up this way, transcribes a 60 s clip identically to
  Raymond's home, apart from ids and dates.
- **What a labmate needs:**
  - the app (a zip of a built copy; macOS 15 asks once, in System Settings ▸ Privacy & Security
    ▸ Open Anyway);
  - `uv`;
  - an ssh key that logs in to `slurm-login.csail.mit.edu` without a password prompt;
  - about 1.3 GB of disk (venv and weights).
- Make Voice stays off for them until Jon OKs his checkpoint.

Everything below is for users outside the lab.

## Recommendation

1. **Now: ship the Python helper inside the app, as a signed and notarized Mac app (route A).**
   It runs the same code as the evals, so its output can be checked to match byte for byte. It
   needs nothing from Jon's server, and it is about 1–2 weeks of work. The cost is a large
   download (about 0.5 GB compressed) and Apple-silicon Macs only.
2. **Later, when the model stops changing every week: a Core ML port (route B).** It gives a
   small app with no Python, works on the iPad, and runs on Intel Macs. It is 4–7 weeks of work,
   and every model change after it needs porting, so it would be wasted effort while the Sa fix,
   reranking and vibrato work are still landing.
3. **A swara.studio endpoint (route C) only if Jon wants to run it.** It's the right route for
   iPad and web users, and it fits goal 3 (collecting edit pairs). But it's Jon's server, Jon's
   compute bill and Jon's privacy policy for uploaded audio, and the app can't upload audio yet.
   Ask him. Don't plan around it until he says yes.

Whatever the route, two things need Jon's answer before anything goes out (see **What Jon must
approve**): the Apple Developer ID the app is signed with, and permission to distribute the
weights.

## Where things stand

The app only works on Raymond's Mac because of four things:

| Dependency | Today | Why it fails elsewhere |
|---|---|---|
| Python | `~/idtap-model/.venv`, made by `uv` (929 MB) | other users have no `uv`, and a uv venv can't be moved |
| Model code | `~/idtap-model/tree`, copied from the cluster by `model_pin.py update` | needs ssh to the cluster |
| Weights | `~/idtap-model/weights/rg_world_tx_weights.pt` (417 MB, fp32, about 104M parameters) | copied from the cluster |
| Signing | ad-hoc (`CODE_SIGN_IDENTITY: "-"`, no team, hardened runtime off; `Apps/project.yml`) | Gatekeeper blocks a downloaded ad-hoc app |

The voice presets (Make Voice) add a second environment and Jon's atsl checkpoint
(`~/idtap-model/atsl`, 975 MB of which the checkpoint is 54 MB). This plan leaves Make Voice out
of public builds until Jon decides.

What's in the venv: torch 490 MB, llvmlite 125 MB (numba's JIT, needed by librosa's pyin),
scipy 82 MB, sklearn 31 MB, sympy 29 MB, matplotlib 28 MB, numpy 25 MB, numba 20 MB.

## The three routes compared

| | A. Python in the app | B. Core ML port | C. swara.studio endpoint |
|---|---|---|---|
| **App size** | about 1.2 GB installed, about 0.5 GB DMG (estimate; measure it). With fp16 weights, about 1.0 GB | about 120–250 MB more than today (model fp16 about 210 MB, 8-bit about 105 MB) | no change |
| **Work** | 1–2 weeks | 4–7 weeks, plus porting every later model change | app side 1–2 weeks (including audio upload); server side depends on Jon's stack |
| **Same output as the evals?** | yes, byte for byte (same code, same pin) | close, not identical; needs a parity check on dev clips | yes (same code on the server) |
| **Model updates** | a new app build (1 GB) | a new app build, after porting | server only, no app update |
| **Offline** | yes | yes | no |
| **iPad** | no (iOS can't run a Python process) | yes (iPadOS 18 target; M-series iPads comfortably) | yes |
| **Intel Macs** | no (torch has no Intel Mac wheels since 2.2) | yes | yes |
| **Signing / notarization** | hard: hardened runtime, sign about 1,000 Mach-O files, JIT entitlement for numba | standard | standard |
| **Mac App Store** | not realistic (sandbox and a Python child process) | possible | possible |
| **Running cost** | none | none | server CPU: about 35 s per minute of audio per job (5× with reranking) |
| **Needs from Jon** | Developer ID, weights OK | Developer ID, weights OK | Developer ID, weights OK, hosting, compute, audio upload and storage, privacy policy |

## Route A: Python inside the app (recommended now)

### What changes

1. **A relocatable Python.** Use a python-build-standalone 3.13 arm64 build (what `uv python
   install` downloads), not a venv. Install the lock `Tools/model/requirements.txt` into it. Put it in
   `IDTAP.app/Contents/Resources/model/python/`.
   - Trim what isn't imported: check whether matplotlib and sympy can go (sympy is a torch
     dependency; matplotlib may be pulled in by librosa only for display). Delete tests,
     headers and `__pycache__` from site-packages.
2. **The model code and weights in the bundle.** `Contents/Resources/model/tree/` and
   `weights/`, with `PINNED.json`. The pin stays the source of truth: a build script copies a
   pinned tree that has already passed `model_pin.py verify`, so no `ssh` at build time on a
   machine that already has the pinned home.
3. **Weights in fp16 on disk, fp32 in memory** (halves 417 MB to about 210 MB). Accept it only if
   the transcriptions of the dev clips are identical, or the differences are listed and Raymond
   agrees. Otherwise ship fp32.
4. **The helper finds the bundled runtime first.** `IDTAP_MODEL_HOME` and `~/idtap-model` stay as
   overrides for development, so Raymond's workflow doesn't change.
5. **Nothing is written inside the app.** A write inside a signed bundle breaks its seal.
   - Precompile `.pyc` before signing and set `PYTHONDONTWRITEBYTECODE=1`.
   - Point `NUMBA_CACHE_DIR` and any other cache to `~/Library/Caches/studio.swara.idtap/`.
6. **One build script**, `scripts/build-release.sh`: build Release, assemble the model folder,
   sign, notarize, staple, make the DMG.

### Signing and notarization

- Needs an Apple Developer Program membership ($99 a year) and a **Developer ID Application**
  certificate. Whose account: see **What Jon must approve**.
- Turn on the hardened runtime (`ENABLE_HARDENED_RUNTIME: YES`). Notarization requires it.
- Sign every Mach-O file in the Python tree (`.so`, `.dylib`, the `python3` binary) with the
  Developer ID and a secure timestamp, from the inside out, then the app. torch, scipy and
  llvmlite together have on the order of 1,000 such files; the script finds them with `file`.
- Entitlements for the helper's Python binary:
  - `com.apple.security.cs.allow-jit` and probably `allow-unsigned-executable-memory`, because
    numba compiles pyin's inner loops at run time through llvmlite;
  - `disable-library-validation` should not be needed if every library carries our signature.
    Try without it first.
- `xcrun notarytool submit --wait`, then `xcrun stapler staple`. Notarization of a 1 GB app
  takes minutes to an hour.
- The app is still not sandboxed (`com.apple.security.app-sandbox: false`). That's fine outside
  the Mac App Store.

### Checks before calling it done

- On a **fresh macOS user account** with no Homebrew, uv, Xcode or ssh keys: install from the
  DMG, open without a Gatekeeper warning, run `IDTAP_TRANSCRIBE_TEST` (11/11).
- Its Piece JSON for the test recording is byte-identical to the one from Raymond's dev install,
  apart from ids and dates.
- Speed and memory on the smallest Mac we want to support (a base M1 with 8 GB). The M3 Max
  figure is 35 s per minute of audio warm and 1.5–2 GB peak; expect 2–3× slower on a base M1.
- `spctl --assess --type execute -vv IDTAP.app` and `codesign --verify --deep --strict` pass.

### Cost to keep in mind

- Each model update means a new 1 GB app build and download. Updates can come later through
  Sparkle; until then, a new DMG is enough.
- Intel Macs are not supported. The app's macOS 15 minimum already rules out older Macs.
- A smaller middle path, if size matters: replace torch (490 MB) with ONNX Runtime (about 30 MB)
  and keep Python for pyin and decoding. It needs the decoder's cached-step calls exported, so
  the pinned code would no longer be called unchanged. Not recommended while the model changes.

## Route B: Core ML port (later)

### What has to be rewritten in Swift or exported

| Piece | Source | How |
|---|---|---|
| CQT front-end features | `features.py` (`librosa.cqt`) | Swift with Accelerate, matched to librosa's output within a stated tolerance. librosa's recursive downsampling makes exact matching fiddly; the main risk |
| Harmonica front end + prefix encoding | `model.py` `HarmonicaFrontEnd`, `prefix_cache` | coremltools export, one model |
| Decoder step with KV cache | `model.py` `step_cached`, `truncate_cache` | Core ML stateful model (macOS 15 / iOS 18, which are the app's minimums) |
| Grammar mask, greedy loop, octave check | `decode.py` (398 lines) | Swift |
| Phrase cutter (pyin voicing + loudness gate) | `transcribe_stem.py` | Swift pyin (an HMM over YIN candidates). `IDTAPAnalysis` already has YIN |
| Sa estimate | `sing_to_idtap.estimate_sa` | Swift (port it after the Sa octave fix lands) |
| Piece building, phrase clipping | `sing_to_idtap.build_piece`, the helper | Swift (the app already has the Piece model) |
| Hum filter | `Tools/model/hum_filter.py` | Swift with Accelerate |
| Reranking (later) | `decode.py`, `rerank_*` | Swift sampling plus the harmonic-fit score |

### Parity check

On the dev pool and the 186 `real_v1` clips (never the sealed test, under the lab's evaluation rules), compared with
the pinned Python:

- identical token sequences on most phrases (set the bar with Raymond, for example 95%);
- within-1-semitone-of-torchcrepe within 0.5 points of the Python helper, with a paired bootstrap
  interval.

### Effort and maintenance

- About 4–7 weeks: 1–2 for the export and stateful decoder, 1–2 for CQT and pyin parity, 1 for the
  decode loop and Piece building, 1–2 for the parity runs and fixes.
- After it, every change to cutting, decoding, Sa or reranking in `transcribe_stem.py` has to be
  ported and re-checked. The Python pin's diff (`model_pin.py update`) shows what changed.
- 8-bit weights (about 105 MB) only after a separate parity check; fp16 first.

## Route C: a swara.studio endpoint

### How it would work

1. The app uploads the recording to swara.studio. This is the audio upload that isn't built yet:
   the API call exists but needs the recording metadata form.
2. It asks the server to transcribe it, with the pinned settings.
3. The server runs the same helper (`idtap_transcribe.py`, same pin), queues the job, and
   reports progress.
4. The app downloads the Piece JSON, or the server saves it as a private piece.

### Points for and against

- **For:** no model in the app; works on iPad and the web; model updates without app updates;
  same code as the evals. It also makes goal 3 easier: the server keeps the model's original
  output, and the edited piece is saved on the same server (with users' consent).
- **Against:** it all depends on Jon: his stack, his deploy, his server costs, a job queue,
  storage of user audio, and a privacy policy for it. It needs the network. Each recording is
  uploaded before anything happens.
- **Compute:** about 35 s of CPU per minute of audio (5× with reranking). 100 five-minute jobs a
  day is about 5 CPU-hours a day, so a GPU isn't needed at first.
- The idtap-platform repo isn't on this Mac, so I haven't checked how the server is built or how
  it already runs its spectrogram and Melodia jobs. That's the first thing to ask Jon.

## What Jon must approve

| Question | Why it's Jon's | Needed for |
|---|---|---|
| **Which Apple Developer account signs IDTAP**, and may it use the `studio.swara.idtap` bundle id and the IDTAP name? | swara.studio and IDTAP are his; the bundle prefix is his domain. The alternative is an MIT / HAI-Res account | A, B, C (any public Mac build) |
| **May the `rg_world_tx` weights be distributed** inside a public app? | The model was trained on recordings from the IDTAP archive and real voices; he knows what their terms allow. Raymond and his advisor may also need to agree | A, B |
| **May his atsl voice checkpoint ship** for Make Voice? | His model (already an open question) | Make Voice in public builds |
| **Would he host a transcription endpoint** on swara.studio: compute, a job queue, storage of uploaded audio, a privacy policy? | His server and costs | C |
| **Audio upload from the app** (the recording metadata form) | his API and data model | C; also useful on its own |
| **Where the DMG is downloaded from** (swara.studio, GitHub, MIT) | if it's swara.studio, it's his site | A, B |

## What Raymond decides

1. The route: A now, B later; or wait for Jon on C.
2. Whether to ask Jon the questions above, and when. Sending them is an outward-facing step, so
   this session won't contact Jon.
3. Which Macs to support (Apple silicon only is the recommendation), and whether fp16 weights
   are acceptable if their output differs slightly.
4. Whether public builds leave out Make Voice until Jon answers.

## Next steps once Raymond picks route A

1. Build the relocatable Python and model folder locally; measure size, then test a fresh user
   account. No signing yet (a few days).
2. fp16 weights check on the dev clips.
3. Signing and notarization, once a Developer ID exists.
4. Base-M1 speed and memory check.

None of this changes `transcribe_stem.py` or other shared model code.
