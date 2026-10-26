# HANDOFF — IDTAPDSP + IDTAPAudio

Owner: the `swift-audio` worker, branch `pkg/audio`. Updated 2026-09-09 after the recording
reader/streamer synchronisation fixes. `swift test --filter IDTAPAudioTests` is green: 58 tests;
the whole suite is 551, 2 skipped, 0 failures.

Read this next to `docs/briefs/audio.md`, which says what was asked for, and `PLAN.md`, which
says why the engine is shaped this way.

---

## The shape of it

One render callback, one musical-time position, no node graph and no parameter timeline.
`idtap_engine_render` is handed a block by AVAudioEngine's source node and produces everything
the app hears: the synthesised parts of the score, the metronome, the tuning drones, auditions
and the streamed recording, all advanced against the same clock. A voice is asked for a
frequency and a gain once per sub-block and interpolates between.

**Sub-blocks are anchored to musical time, not to the output block.** A sub-block ends at the
next multiple of 32 *musical* frames, so a render is bit-identical however the caller carves it
up. Two things follow that are worth more than they cost: the offline renderer in the tests
produces **bit-identical** output to the device, and — with the loop points snapped to whole
musical frames — every pass of a loop reproduces the one before it exactly.

Bit-identical needed one more thing than the grid. A caller's buffer can end inside a 32-frame
musical cell, and if the parameter updates follow the truncated slice they move with the buffer
size. So every continuous parameter is evaluated over the whole cell — the frequency at the
cell's end, the gain at its midpoint — while the ramp increment is recomputed over the frames
that remain, which comes out to the same increment on the continuation. Events still fire over
the slice actually rendered. `testRenderIsIndependentOfBlockSize` asserts exact equality across
buffers of 1, 7, 32, 64, 337, 480 and 1024 frames, and
`testBlockSizeIndependenceHoldsForEveryVoice` does the same for a delay line, a filter cascade
and a per-sample noise source.

**Noise is a function of musical time, not of state.** Every stochastic source — the pluck
burst, the sarangi's bow, the Klatt breathiness and aspiration — is drawn from a counter-based
hash keyed on the absolute musical sample index (`dsp_util.h`, `hashNoise`). Nothing is a
stateful generator whose sequence depends on how many samples have been asked for. That is
what makes the block-size independence above hold for noisy voices too, and what makes a loop
pass reproducible.

**Threading.** `render` runs on the audio thread and allocates nothing, locks nothing and frees
nothing. Everything else runs on one control thread. Things that must land in order at a block
boundary (score swaps, seeks, auditions) go through an SPSC command queue; things that are just
values (gains, speed, transposition) are relaxed atomics. A replaced `Program` — the score plus
the voices sized for it, built together on the control thread — is handed *back* through a
second SPSC queue and deleted there on the next control call.

---

## Layout

```
Sources/IDTAPDSP/
  include/idtap_dsp.h     the C ABI (owned here; additions are fine, renames need a message)
  src/engine.cpp          transport, score cursors, mixing, recording, the render loop
  src/score.{h,cpp}       the engine's owned copy of a Score
  src/dsp_util.h          hash noise, one-pole, biquads, Klatt resonator, fractional delay
  src/exciter.h           the pink-noise excitation burst
  src/ring.h              the SPSC recording ring (chunked, positions carried per chunk)
  src/commands.h          the SPSC command queue
  src/vowels.{h,cpp}      the Klatt formant table
  src/debug_alloc.cpp     the malloc counter the real-time-safety test uses
  src/voices/             ks, chikari, sarangi, klatt, woodblock, sine
  src/stretch/            Signalsmith Stretch + signalsmith-linear, vendored
  licenses/               MIT licences for both vendored libraries
Sources/IDTAPAudio/
  AudioEngine.swift       the facade: device output, transport, mix, offline render
  RecordingStreamer.swift AVAudioFile decode on an I/O thread into the ring
  ScoreMarshal.swift      Score (Swift) → idtap_score (C)
```

---

## What the voices are, and where they differ from the web

The web app's worklets are the reference sound. The port keeps their topology and fixes the
defects the brief called out. Every divergence below is deliberate and tested.

### Sitar — `voices/ks.{h,cpp}`

Karplus-Strong exactly as `karplusStrong2.worklet.js` has it — `x = excitation +
onePole(delayOut, cutoff)`, output ×8, then a 5 Hz DC blocker and a low-pass tracking the piece
fundamental × 8 — with two corrections:

- **the delay line is read with cubic Lagrange interpolation**, so its length is continuous
  rather than truncated to whole samples;
- **the loop filter's own phase delay is subtracted from that length.** The one-pole contributes
  about a sample of delay at `Cutoff = 0.5`, which the web ignores.

Together those are worth up to ~30 cents near 900 Hz. Measured, on the offline render path:

| nominal | measured | error |
|---|---|---|
| 110 Hz | 110.011 Hz | +0.17 cents |
| 220 Hz | 220.019 Hz | +0.15 cents |
| 440 Hz | 440.019 Hz | +0.07 cents |
| 880 Hz | 880.002 Hz | +0.004 cents |

A glide from 220 to 440 measures 311.5 Hz at its midpoint against a geometric 311.13 (0.13 %).

**The tracking low-pass follows the note, not the piece fundamental.** Synths.vue:780 automates
`lpNode.frequency` alongside the string's own frequency (`lpEnv[i] = transp * traj.compute(...)
* 2 ** 3`); the fundamental, from `Score.tuningTones[0]`, only sets the corner's value at spawn.
The port had it fixed at the fundamental × 8, which made every high note duller than it should
be. Fixed, and worth knowing about because it was invisible until someone read the scheduling
code beside the worklet.

Two smaller things fell out of the same reading. A silent segment carries no pitch contour, and
the port was asking it for one, getting log2 of nothing and retuning the ringing string to 1 Hz;
a stopped transport did the same. Both now pass zero to `KSVoice::beginSubBlock`, which means
"hold" — a plucked string is never gated off, it decays at the pitch it had.

### Chikari — `voices/chikari.{h,cpp}`

Four Karplus-Strong loops sharing one excitation, `Cutoff` 0.7, output ×4 ÷ 4, then the mixer's
DC blocker. The web staggers a strum twice over — `sendChikariStrum` delays each burst by
`strumDelay` in string-index order, and the worklet's `initDelay` lines stagger the shared
excitation by ~2 ms in frequency order. **The port does it once**, in frequency order, using the
Score's `strumDelay`, which is what `docs/briefs/audio.md` asks for and removes a bank of delay
lines.

### Sarangi — `voices/sarangi.{h,cpp}`

The bowed waveguide from `sarangi.worklet.js`, unchanged in structure: bandpassed white noise
bow at 800 Hz Q 1, two half-period delay lines, feedback 0.98, a 0.4 one-pole in the loop, five
parallel body resonators at 185/275/405/460/530 Hz summed ×0.2, a 10 kHz notch. Same two
tuning corrections as the sitar. `BowGain` is the silence-edge envelope (0 → 0.5 over 10 ms out
of silence, back over the last 10 ms into silence); `Gain` is the Score's automation.

### Voice — `voices/klatt.{h,cpp}`

A cascade Klatt synthesiser. The web runs a minified build of `chdh/klatt-syn`, which is
pitch-synchronous: it rounds the period to `round(sr / f0)` samples and rebuilds every
per-period parameter there, quantising the rendered pitch to a staircase — about 6 cents at
150 Hz and 24 cents at 600 Hz. For a transcription player whose whole job is to reproduce a
pitch contour that is not acceptable, so **the glottal source runs on accumulated phase**, using
the closed form of KLGLOTT88 derived in the Python port at
`~/Documents/2026/MIT/projects/idtap/autotranscribe-synth-loss/src/atsl/synth/source.py`:

```
g(x) = (5/3)x − (5/2)x² − (5/2)x/L      on x = frac/ρ ∈ [0, 1), zero on the closed phase
```

Downstream it follows klatt-syn's coefficients exactly: flutter from three incommensurate
sinusoids at level 0.15, breathiness at −25 dB inside the open phase, low-passed aspiration at
−25 dB attenuated by 0.5 over the second half of each period, six cascade resonators, the
`Resonator.set(0, sr/2)` output low-pass. F1–F3 and B1–B3 come from the vowel table with the
300 ms onglide; F4–F6 stay at the worklet's own defaults (3168/4135/5020 Hz, bandwidths
102/816/596), because the app never varies them.

The vowel table is verified against `Synths.vue:104-120` through `vpIdxs`, all eleven vowels,
F1 F2 and F3:

```
a   627/1214/2554  (table 620/1220/2550)     ū   322/ 881/2190  (320/ 900/2200)
ā   642/1012/2606  (630/1040/2600)           ē   325/2026/2595  (330/2020/2600)
i   414/1807/2571  (400/1800/2570)           ai  513/1681/2491  (530/1680/2500)
ī   307/2084/3132  (290/2070/2960)           ō   466/ 885/2299  (450/ 900/2300)
u   491/1165/2385  (500/1180/2390)           au  716/1210/2608  (700/1220/2600)
                                             _   627/1214/2554  (620/1220/2550)
```

Worst error 5.9 % (ī F1, the lowest formant in the table); everything else inside 4 %.
`VowelTests` also pins the onglide — ē moves F2 from 1720 to 2020 over the first 300 ms of a
note, while i and ai, the two rows the web deliberately holds, do not move.

**One thing is not ported: klatt-syn's AGC.** It normalises the whole synthesised signal to
0.18 RMS offline, which a real-time engine cannot do. `KlattVoice::kTrim` is a fixed constant
in its place, calibrated so a sustained vowel lands near that level. The consequence is that
vowels differ from one another in loudness by a few dB where the web would have flattened them.
If that turns out to matter by ear, the fix is a slow RMS tracker with a long time constant, not
a per-note normalisation — the latter would pump on every onset.

### Metronome and drones — `voices/woodblock.h`, `voices/sine.h`

`woodblock.ts` as written: sines at f and 2.7 f through one envelope (1 ms linear attack, then
an exponential decay to 0.0001 by 120 ms), with a 15 ms burst of noise frequency-modulating the
upper sine. Vibhag 600 Hz at 0.6, matra 900 Hz at 0.4. Clicks land within 2 ms of their pulse
times. The two oscillators are summed under one envelope, so a vibhag click reaches 2 × 0.6 and
clipped on its own at unity gains; `kMetronomeTrim` stands in for the web's metronome bus gain,
which never reaches the Score, and `VoiceTests` now asserts the metronome does not clip. Drones are one sine per sargam degree with a 10 ms gain ramp so toggling one does not
click, and the web's 0.25 master on the tuning bus.

### Articulations

`playSitarArticulations` (Synths.vue:710-752) sends the same excitation burst for pluck,
hammer-off, hammer-on and slide, differing only in amplitude (0.5 / 0.5 / 0.3 / 0.1), which Core
has already resolved into the Score. That matched. Two things did not:

- **A consonant used to pluck the string.** `IDTAP_ART_CONSONANT` fell through to the default
  branch. The web sends nothing for it — it is a vocal boundary — and now neither do we.
- **Dampen restores the base cutoff, not the live one.** The web reads `to.cutoff.value` at the
  moment the dampen fires and ramps back to that, so a dampen landing inside another one reads
  zero, restores zero, and the string is dead for the rest of the piece. Deliberate divergence,
  tested by `testOverlappingDampensDoNotKillTheString`.

The dampen envelope itself matches exactly: cutoff → 0 over 25 ms, held 25 ms, back over 5 ms.
Measured decay of a damped string: down 10× by 60 ms, 200× by 200 ms. (It takes longer than the
envelope because the delay line still has to drain what is circulating in it — with `Cutoff` at
zero the one-pole becomes a sample-and-hold that keeps re-injecting its last value. The web has
the same behaviour; the DC blocker on the output is what makes it inaudible.)

### Instrument trims

The web's mixer applies `outGain × 0.707` and a set of per-track "ext" gains that live in the
UI and never reach the Score. `kSitarTrim`, `kChikariTrim`, `kSarangiTrim` and `kVocalTrim` in
`engine.cpp` stand in for that chain. They were set by measurement, not by ear: at the original
values the sitar's RMS was seven times below the sarangi's. If the mix wants adjusting, those
four constants are the place.

---

## Transport, loops and seeking

`musicalFrames` is the position in musical samples and may be fractional when the speed is not
1. Loop points are snapped to whole musical frames on `set_loop`, so a loop is an exact number
of samples long.

**A loop wrap resets the voices, exactly as a seek does.** That is also what the web does — it
reschedules every synth when a loop restarts — and it is what makes pass N reproduce pass N−1
sample for sample. `testLoopPassesAreIdentical` measures a maximum difference of 0 against a
1e-4 budget.

Seeking binary-searches the segment cursors, resets every voice, publishes the recording
position the streaming thread should re-seek to, and frees the ring (see below). Enabling or
moving a loop while the playhead is already past its end jumps to the loop start and does all of
the same — it used to reset the voices but leave the recording behind, which silenced it for good.
A negative loop start is clamped to 0 (−1 is the "nothing wanted" sentinel on the recording side).

Speed is clamped to 0.25 … 2.0. Transposition is cents, applied to the synths as a frequency
multiplier and to the recording through the stretcher's pitch shift.

---

## The recording path

Swift decodes; the engine never touches the filesystem.

`RecordingStreamer` opens the file with `AVAudioFile`, converts to interleaved stereo float at
the engine's sample rate with `AVAudioConverter`, and pushes 1024-frame chunks into
`RecordingRing` from a dedicated thread. **Each chunk carries the musical frame position of its
first frame**, which is what lets the two sides resynchronise without either taking a lock: the
reader releases chunks that are behind the position it wants and outputs silence until the
writer has caught up. Chunks *ahead* of the reader are left in place — it will get to them. (An
earlier version dropped them, on the theory that only a backwards seek could produce one; but the
stretched reader legitimately runs ahead of the transport, and falling back to the plain path
tripped the same rule and emptied the ring for good. See the next section.)

`offsetSeconds` / `lengthSeconds` map the piece's excerpt onto the file: musical time 0 is
`offsetSeconds` in, and both the decoder and `recordingLength` stop after `lengthSeconds`.

Two bugs worth knowing about, both now fixed and both found by the same test:

- **`AVAudioConverter` latches end-of-stream.** Once the streaming thread reached the end of the
  file, `reset()` did not reliably clear that, and every seek afterwards produced silence — the
  recording was dead for the rest of the session. The converter is rebuilt on each seek instead.
- **A seek used to leave the ring full of what had been buffered for the old position**, so the
  streaming thread had nowhere to put the new data and playback resumed with a gap.
  `RecordingRing::dropStale` frees it at the moment of the jump. It is called **only** from
  `recordingJump`, never per render: the stretcher legitimately reads ahead of the transport, so
  a call from the render path throws away exactly the frames it is about to need.

### Keeping the reader and the streamer in step

The two sides share nothing but the ring and one atomic, `recordingWanted`, which the streamer
consumes on read. The streamer decodes forwards from wherever it was until told otherwise, so
**every discontinuity in the reader's position has to be announced**, and all of them go through
one helper, `idtap_engine::recordingJump(position)`: forget the stretcher's priming, publish the
position, `dropStale`. Its callers are the seek, both loop-wrap branches, the stretched → plain
switch in `renderRecording` (speed back to 1 with transposition 0: the stretched reader was
`inputLatency + speed × outputLatency` ≈ 4560 frames ahead, and those frames are gone from the
ring), and the `RecordingReset` command. A score swap is *not* a jump — the transport does not
move — so `resetVoices` no longer clears `stretchActive`; it used to, and the re-prime at the
transport position went the same way as the speed switch.

A re-prime after a jump tolerates a starved ring. The jump has just emptied it and the streamer
has not refilled it yet; the old code primed on the zeros `read` returned, put the input
position `primeLen` frames ahead, and then dropped the real frames as stale when they arrived a
few milliseconds later — a ~100 ms hole after every seek and on every pass of a loop at any
speed other than 1. Now the prime only goes ahead once `read` has returned the frames it asked
for (or what is left of the recording, near its end); until then the sub-block is silent and
nothing is consumed, because `read` releases only what is behind the position asked for.

A new recording is announced the same way. `recording_set_length` queues `RecordingReset`; the
audio thread drops everything the ring holds — decoded from the *previous* recording, at
positions that are still valid, so up to 1.3 s of the wrong file would otherwise play — and
publishes the transport position. `RecordingStreamer.run` pushes nothing until it has been told
a position once (it used to start at 0 on its own), and `stop()` waits for the thread to leave
before `recording_clear`, so a late push from the old thread cannot land beside the new thread's
— the ring is single-writer.

What is deliberately *not* guarded: a jump nobody announced. The ring no longer drops ahead
chunks as a safety net, so an unannounced backwards move now stalls on silence until the reader
reaches the front chunk (a hole the size of the move), where before it emptied the ring and went
silent until the next seek. Both are bugs; the new failure is the smaller one, and
`RecordingSyncTests` exercises every jump site with a fake streamer serviced between render
blocks, so a new one that forgets `recordingJump` should show up there.

### Opus

**`AVAudioFile` opens Ogg Opus natively. libopus does not need vendoring.** Verified against two
real transcriptions: a 16 MB, 30-minute mono file (88,031,303 frames at 48 kHz) and a stereo
excerpt, both decoding to Float32 at 48 kHz through the normal `processingFormat` path. mp3 and
wav open the same way. This was reported to the integrator early because it affects what the API
worker chooses to download.

Caveat: verified on macOS only. The codec comes from AudioToolbox, which is the same framework
on iOS, so it is very likely fine there, but nobody has run it on a device yet.

### Time-stretch

Signalsmith Stretch (MIT) is vendored in `src/stretch` together with the `signalsmith-linear`
headers it needs; licences are in `Sources/IDTAPDSP/licenses/`. It is configured with
`presetCheaper` and split computation, primed with `outputSeek` after every jump once the ring
can supply the priming frames (above), and
**bypassed entirely when the speed is 1 and the transposition is 0** — which is the common case
and, given what it costs, worth the branch. `StretchTests` pin that half speed and double speed
keep the recording's pitch while varispeed would not.

---

## Measured cost

Best of five batches of 400 256-frame blocks (5333 µs of audio each), on an M-series machine.
Release in the left column; the debug build the test suite actually runs in on the right.
`swift test --filter PerformanceTests` reprints these; there is no assertion, because a
threshold would either never fire or fire for nothing.

| | release | debug |
|---|---|---|
| empty engine (transport only) | 0.25 µs | 1.30 µs |
| sitar, 1 string | 5.24 | 10.86 |
| sitar, 2 strings + chikari | 7.93 | 49.86 |
| sarangi, 1 string | 3.15 | 21.66 |
| vocal (Klatt), 1 string | 4.67 | 22.05 |
| metronome, 4 pulses a second | 2.01 | 4.41 |
| 7 tuning drones | 5.60 | 12.13 |
| recording, unity speed (bypassed) | 0.58 | 4.12 |
| recording, 0.75 speed (stretched) | 19.86 | 399.84 |
| 4-track score + metronome + drones | 33.46 | 167.14 |
| the same, with the recording at 0.75 | 52.23 | 564.89 |

A full piece — four tracks of two strings, two chikaris, the metronome, seven drones and a
time-stretched recording — is **1 % of one core in release**, about 100× real time. The
stretcher is the single largest item by a wide margin.

### Allocations

Zero, over 937 render calls (10 s) of a score with two sitar strings plucking and dampening, a
chikari strumming, a bowed string, a voice with gain automation, the metronome, two drones and
an audition all sounding at once.

The counter is libmalloc's own `malloc_logger` hook, filtered to the rendering thread, exposed
as `idtap_debug_alloc_watch_begin` / `_end`. The render loop had to move into C
(`idtap_debug_render_blocks`) because a Swift `for` loop in a debug build allocates twice per
iteration by itself, which is what the first version of that test was actually measuring. A
companion test allocates on purpose and asserts the hook sees it, so a zero cannot be a silent
no-op.

---

## ABI additions

Three debug-only functions, no changes to any existing signature:

```c
void    idtap_debug_alloc_watch_begin(void);
int64_t idtap_debug_alloc_watch_end(void);
int64_t idtap_debug_render_blocks(idtap_engine*, float* l, float* r, int32_t frames, int32_t blocks);
```

`idtap_engine_recording_set_length` now also queues a ring reset and a wanted-position publish
(documented in the header); `idtap_engine_recording_wanted_position` is published at every jump,
not only after seeks. No signatures changed.

On the Swift side: `AudioEngine.rawHandle`, `renderRaw`, `render(left:right:frames:)`,
`renderOffline(duration:blockFrames:restart:)`, `unloadRecording`, `recordingLengthFrames`,
`recordingSourceFormat`, and `AudioEngine.vowelIndex(for:)` — which is how Core should fill
`ScoreSegment.vowel`, since the table lives in IDTAPDSP.

---

## Tests — 58 in `Tests/IDTAPAudioTests`

| file | what it holds |
|---|---|
| `SitarTests` (5) | tuning at 220 and 880, glide midpoint, pluck onset within 1 ms, silence before the pluck |
| `VoiceTests` (8) | sarangi and all eleven vowels finite / non-silent / unclipped, sarangi glide, chikari strum, metronome timing, drone pitch, vowel lookup |
| `VowelTests` (3) | every vowel's F1 F2 F3 against the table, the 300 ms onglide, the two held rows |
| `ArticulationTests` (5) | burst amplitudes, dampen mute and release, overlapping dampens, consonant, dampen decay profile |
| `TransportTests` (8) | loop containment, loop determinism, bit-exact block-size independence (twice), half speed, seek, transposition, pause |
| `RecordingTests` (4) | playback and seeking around a banded fixture, gain and muting, the excerpt window, switching recordings |
| `RecordingSyncTests` (9) | every jump of the recording reader against a fake streamer: speed → 1 and transposition → 0 while playing, a score swap while stretched, a loop enabled behind the playhead, no hole after a seek or a wrap at half speed, a new recording requested from the transport, switching recordings, a negative loop start |
| `StretchTests` (5) | unity bypass, half and double speed keep pitch, transposition, musical time under stretch |
| `RealtimeSafetyTests` (3) | zero allocations in render, the hook's own self-check, score swaps while playing |
| `PerformanceTests` (1) | the table above; prints, never asserts |
| `FixtureTests` (4) | the conformance fixtures load, sound, round-trip through JSON, and expand a sweep geometrically |
| `SmokeTests` (2) | from M0 |

`TestSupport.swift` carries the analysis: a radix-2 FFT with parabolic peak interpolation, a
normalised-autocorrelation pitch estimator for glides (a spectral peak smears when the pitch
moves across the window), a formant reader, onset detection and score builders.

Reading formants off a synthesised voice was the awkward part and the approach is worth knowing
before anyone changes it: the spectrum peaks at harmonics of f0, so a bare peak-pick is
quantised to the fundamental — 18 % of F1 at 110 Hz. Cepstral liftering left ringing artefacts.
What works is fixing it on the *synthesis* side: render each vowel over a 90 → 200 Hz glide,
wide enough that every harmonic band from the second upwards overlaps its neighbour, so the comb
fills in while the fixed formant envelope stays put.

---

---

## The synth-conformance harness — half built, paused

Everything above is checked against the web app's *source* and against measurements, never
against what the web app actually produces. That gap is real: the tracking-low-pass bug in the
sitar sat undetected through 46 passing tests and was found by reading Synths.vue more
carefully, which is not a repeatable process. The harness is meant to make it repeatable.

Work stopped part-way at Jon's request. Here is exactly where it is.

### Done, on `pkg/audio`

**`Sources/IDTAPScore/ScoreDocument.swift`** — a JSON form of a Score, additive: nothing in
`Score.swift` changed. It is hand-written rather than synthesised `Codable` over the model,
because the same file has to be read from JavaScript: instruments and articulation kinds are
names, and a segment's pitch is normally a `sweep` (two frequencies in Hz and a point count)
that both sides expand the same way, rather than a few hundred `log2` values nobody can check.
An explicit `logFreq` is still accepted for contours a sweep cannot describe.

**`Fixtures/synth/*.json`** — ten short scores: sitar steady at 220 and at 880, a glide,
pluck-and-dampen, the hammer/slide amplitudes, a chikari strum, a sarangi glide, two vowels
(`a` and `ī`), and the metronome. `FixtureTests` renders every one of them through this engine
and asserts it is finite, audible and unclipped — which is worth having on its own, since a
fixture that quietly stopped sounding would make a comparison pass for the wrong reason.

**A worktree for the web side**, empty apart from the branch:
`~/Documents/2026/MIT/projects/idtap/idtap-swift-wt/platform-synth`, branch `feat/synth-conformance`,
off `idtap-platform` at `40b99980`. No commits on it. `Fixtures/synth/web/` is gitignored.

### Not done: the web renderer and the comparison

The renderer has to load the app's own worklets into an `OfflineAudioContext` in headless
Chrome and schedule the fixture scores the way `Synths.vue` does. The research for it is done,
so whoever picks it up should not need to repeat it:

- **No dependencies are needed.** Chrome is at `/Applications/Google Chrome.app`, Node is
  v26 — which has a global `WebSocket` — so the driver can be a single `.mjs` that serves the
  page and the worklets over `http.createServer`, launches
  `--headless=new --remote-debugging-port=…`, and drives it over CDP with `Runtime.evaluate`
  and `awaitPromise`. Puppeteer is not installed in either repo and does not need to be. The
  page must be served over `http://127.0.0.1`, not `file://`, or `audioWorklet.addModule` is
  blocked by the opaque origin.
- **The worklets are plain scripts**, no `import`/`export`, so they can be served straight out
  of `src/audioWorklets/`. Processor names: `karplusStrong` (karplusStrong2.worklet.js),
  `chikaris4`, `sarangi`, `klatt-synth` (klattSynth2.worklet.js, a minified build of
  `chdh/klatt-syn`).
- **Graphs to reproduce**, from `Synths.vue`: sitar is
  `karplusStrong → highpass 5 Hz → lowpass (automated to note × 8) → intGain → extGain →
  outGain × 0.707`, with excitation bursts connected to the worklet's *input*; chikari is
  `chikaris4 (Cutoff 0.7, per-string freq and gain) → mix → highpass 5 Hz → gains`, strum
  delays posted to the worklet as `{type:'setStrumDelays'}` in ascending-frequency order;
  sarangi is `sarangi (Frequency/BowGain/Gain, BandPassFrequency 800, Q 1) → intGain → submix
  → extGain`; the voice is `klatt-synth (f0, f1..f3, b1..b3, flutterLevel 0.15, extGain 0.125)
  → envGain → intGain → extGain`. The metronome is `src/synths/woodblock.ts`, ~120 lines of
  plain TypeScript that can be transcribed into the page.
- **Scheduling**: pitch goes in as `setValueCurveAtTime` over a curve sampled every 20 ms
  (`valueCt = round(durTot / 0.02)`), *not* the 5 ms the Score carries; the low-pass curve is
  the same values × 8. Articulation bursts are `sendBurst` with `atk 0.05, dur 0.01` and the
  amplitude the Score carries. The dampen is four `cutoff` automation points at
  `+0, +0.025, +0.05, +0.055`.
- **Open question**: `control.params.outGain`, `extSitarGain`, `extSarangiGain` and `dampen`
  are user-facing mixer values that never reach the Score, and the defaults were not tracked
  down. The comparison should normalise both signals to the same RMS before comparing spectra
  and not try to match absolute level — the port folds that whole chain into the instrument
  trim constants anyway.

### What the comparison should and should not assert

Worth being clear about, because a naive diff would be worse than nothing:

- **Not sample-for-sample.** The web's pluck burst, sarangi bow and Klatt aspiration all use
  `Math.random()`, so its output is not reproducible even against itself.
- **Not pitch, everywhere.** The port deliberately disagrees with the web on tuning: the web's
  integer delay line and uncompensated loop filter make it flat by up to ~30 cents near 900 Hz,
  and its Klatt is pitch-synchronous, quantising f0 to ~6 cents at 150 Hz and ~24 at 600 Hz.
  `sitar-steady-880` exists precisely to measure that gap, not to close it. Each fixture needs
  to declare its own expectation — "agrees within 5 cents" or "differs, by about this much, for
  this reason" — rather than one blanket tolerance. That per-fixture manifest is not written
  yet, deliberately: the tolerances should come from measurements, not from guesses.
- **Do assert**: onset times within 2 ms (articulations and metronome clicks, where both sides
  should agree exactly), the band-level spectral envelope after RMS normalisation, and pitch
  within 5 cents on the fixtures where no deliberate divergence is expected
  (`sitar-steady-220`, `sitar-glide-220-440`, `sarangi-glide`).

## Not done

- **Klatt AGC**, as above — a fixed trim in place of klatt-syn's offline normalisation.
- **iOS is untested.** The code paths are there (`AVAudioSession .playback`, the same
  AudioToolbox codecs) but nothing has run on a device or a simulator.
- **The stretched → plain switch has a short hole** — the streamer's own latency, a few
  milliseconds for a local file — because the frames between the transport and the stretcher's
  lookahead have already left the ring and must be decoded again. Keeping the last ~5000 frames
  around would close it; nobody has asked.
- **A starved ring at speed ≠ 1 stays silent until it holds the priming frames** (~100 ms of
  input), where the plain path plays whatever has arrived. That is the cost of not priming on
  zeros; it only shows with a decoder slower than the WAV/Opus ones measured here.
- **The jor string has no separate voice.** `strings[1]` on a sitar track runs the same
  `KSVoice` as `strings[0]`, where the web bypasses the DC blocker and tracking low-pass for the
  jor. Nobody has said whether that difference is audible.
- **Consonants do nothing at all.** `IDTAP_ART_CONSONANT` is now correctly ignored on strings,
  but the brief's idea of a short aspiration burst on the voice is not implemented.
- **`renderOffline` mixes to mono.** Fine for tests; a stereo offline bounce would need a new
  entry point.
