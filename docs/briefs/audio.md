# Brief: IDTAPDSP + IDTAPAudio (fleet session `swift-audio`, branch `pkg/audio`)

You own `Sources/IDTAPDSP`, `Sources/IDTAPAudio`, `Tests/IDTAPAudioTests` in the worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/audio`. Read `PLAN.md` first. Do not edit other
packages. You own the C ABI header `idtap_dsp.h`; additions are fine, renames need a message to
the integrator. `Sources/IDTAPScore/Score.swift` is the input format; read it carefully.

## Goal

A real-time engine that plays a `Score` plus a streamed recording on one sample clock, in C++
behind the C ABI, hosted by AVAudioEngine from Swift, with an offline render path used by the
tests. The web app's synths are the reference sound; the engine fixes their known defects
(integer delay lines, block-rate frequency).

## Reference (read-only)

- `idtap-platform/src/audioWorklets/karplusStrong2.worklet.js` — sitar string (100 lines):
  2048-sample delay, one-pole loop filter `y = c·x + (1−c)·y1` with `Cutoff`, output ×8;
  outside the worklet: highpass 5 Hz (DC block), lowpass tracking `fundamental × 8`, gains
  (Synths.vue:270-392 for the graph and constants: `cutoff = dampen` param, outGain × 0.707).
- `chikaris4.worklet.js` — four such strings, per-string freq/gain, strum delays ≈ 2 ms per
  string sorted low→high (Synths.vue:300-321), excitation shared; `cutoff 0.7`.
- `sarangi.worklet.js` — bowed waveguide: bandpassed white noise bow (`BandPassFrequency` 800,
  Q 1), two half-period delay lines, feedback 0.98, one-pole smoothing 0.4, five parallel body
  resonators at 185/275/405/460/530 Hz (Q 1) summed × 0.2, notch 10 kHz bw 1.4, `BowGain`
  envelope (0 → 0.5 over 10 ms at note start, back to 0 over 10 ms at note end when the
  neighbour is silence, Synths.vue:892-960), `Gain` from automation.
- `klattSynth2.worklet.js` — minified Klatt (registerProcessor 'klatt-synth'), 45 parameters
  (names in the file). It is a build of the MIT-licensed `klatt-syn` TypeScript by chdh; port
  from that source (fetch from GitHub `chdh/klatt-syn`, `src/KlattSyn.ts`) rather than the
  minified bundle. Parameters used by the app: `f0`, `f1..f3`, `b1..b3`, `flutterLevel 0.15`,
  `extGain` (automation), plus the fixed defaults. Vowel table: Synths.vue:104-120
  (`vowelParams`, 15 rows × [start,end] × [f1,f2,f3,b1,b2,b3]) and the mapping
  `vowels = ['a','ā','i','ī','u','ū','ē','ai','ō','au','_']`, `vpIdxs = [7,6,1,0,9,10,2,3,8,5,7]`,
  with a 300 ms linear ramp from the start set to the end set at each note start
  (Synths.vue:1009-1060). `envGain` 10 ms fades at silence edges. Also see the Python port with
  a continuous-phase glottal source, which is what we want (integer periods quantise pitch):
  `~/Documents/2026/idtap_project/autotranscribe-synth-loss/src/atsl/synth/source.py`.
- Pluck excitation: pink-noise burst (Paul Kellet filter), `dur 0.01`, linear attack, amplitude
  ×2 (Synths.vue:123-175). Articulation amplitudes come in the Score. Dampen: ramp `Cutoff` to
  0 over `lagTime` then hold 25 ms then back over 5 ms (Synths.vue:723-750; find `lagTime`).
- Metronome: `src/synths/woodblock.ts` — two sines (f, 2.7f), 1 ms attack, 120 ms exponential
  decay, noise FM on the second oscillator for 15 ms; vibhag 600 Hz amp 0.6, matra 900 Hz 0.4.
- Tuning sines: one sine per degree, master 0.25.
- Recording: `EditorAudioPlayer.vue` — 48 kHz context, `AudioBufferSourceNode` with
  `loop/loopStart/loopEnd`, region speed via offline SoundTouch, pitch via rubberband. We replace
  all of it with in-engine streaming + stretch.

## Design (do it this way)

- **Layout**: `src/engine.cpp` (transport, score storage, mix), `src/voices/{ks,chikari,
  sarangi,klatt,woodblock,sine}.{h,cpp}`, `src/exciter.h` (pink burst), `src/ring.h` (SPSC
  ring for recording PCM), `src/commands.h` (SPSC command queue), `src/stretch/` (see below),
  `src/score.h` (owned copy of the score with per-string cursors). C++17, no exceptions on the
  audio path, no allocation in `render`. `-O2` via `cxxSettings: [.unsafeFlags(["-O2"])]` is
  NOT allowed in SwiftPM for dependencies; rely on release builds and keep debug fast enough.
- **Score copy**: `set_score` deep-copies into contiguous arrays on the control thread and
  publishes via `std::atomic<Score*>`; the audio thread swaps it in at block start; the
  previous one is deleted on the control thread at the next control call (keep a "retired"
  slot). Never free on the audio thread.
- **Render loop**: block → 32-frame sub-blocks; per sub-block compute `t0`, `t1` in musical
  time from `speed`; split at loop end; for each string advance a cursor over segments
  (binary search on seek), evaluate `logFreq` at sub-block edges and interpolate per sample in
  log2, apply transposition (cents → multiply), fire articulations whose time ∈ [t0, t1) at
  their exact sample offset, run the voice. Silent segments: no excitation; sitar keeps ringing
  (natural decay), sarangi bow gain → 0, klatt env → 0.
- **Karplus-Strong with fractional delay** (linear or first-order allpass) — the web's
  integer delay quantises pitch by up to ~30 cents near 900 Hz; the port must not.
- **Audition voices**: one spare voice per instrument, triggered by `audition`.
- **Recording path**: Swift decodes with `AVAudioFile` (48 kHz float, stereo) on a dedicated
  thread and pushes into the engine ring via `recording_push`, honouring
  `recording_wanted_position` after seeks. The engine reads the ring at `speed` through a
  stretcher. Stretcher: vendor **Signalsmith Stretch** (MIT, header-only,
  `github.com/Signalsmith-Audio/signalsmith-stretch`, single header `signalsmith-stretch.h` +
  its dsp headers) into `src/stretch/`; when `speed == 1` and transposition == 0 bypass it.
  Transposition applies to the recording through the stretcher's pitch shift.
- **Opus**: check whether `AVAudioFile(forReading:)` opens an Ogg `.opus`. If it does not,
  say so in HANDOFF and implement the fallback with the system `AudioFileStream`? No — the
  fallback is vendoring `libopus` + `libopusfile` (BSD) as a C target; do the check first and
  report before vendoring (message the integrator; it affects the API worker's media choice
  because the server also serves `.mp3` and `.wav`).
- **Swift facade**: `AudioEngine` in `Sources/IDTAPAudio/AudioEngine.swift` already declares
  the public API; implement `startOutput` with `AVAudioEngine` + `AVAudioSourceNode` (render
  block calls `idtap_engine_render` into de-interleaved buffers), `loadRecording`, and the
  I/O thread. On iOS set `AVAudioSession` category `.playback`. Keep the public surface; add
  what you need.
- **Levels**: `peak_level` per block for a meter.

## Deliverables and acceptance (tests in `Tests/IDTAPAudioTests`)

1. Offline render of a one-segment sitar score at 220 Hz → dominant partial within 2 cents of
   220 Hz (FFT peak with parabolic interpolation, write the helper), and at 880 Hz (this is the
   fractional-delay check).
2. A glide segment 220 → 440 Hz over 1 s: instantaneous pitch estimate at 0.5 s ≈ 311 Hz
   (geometric midpoint) within 1 %.
3. Articulations: a pluck at 0.25 s produces an energy onset within 1 ms of 0.25 s.
4. Sarangi and vocal segments render non-silent, no NaN/Inf, peak < 1.0.
5. Loop: score 2 s long, loop [0.5, 1.0), render 3 s → `musical_time` never leaves the loop
   after entering, and the rendered audio of loop pass 2 equals pass 1 within 1e-4 (determinism;
   seed the noise generator per articulation from its time).
6. Speed 0.5 renders the 1 s glide over 2 s of output (pitch at output 1.0 s ≈ 311 Hz).
7. Metronome: pulses at known times produce onsets at those times.
8. RT safety: a test that renders 10 s with a custom allocator hook counting `malloc` calls
   during `render` (override `operator new` in the test binary or use `malloc_zone` stats) —
   zero allocations after the first block.
9. Recording: with a WAV fixture generated in the test (1 kHz tone), push through the ring and
   render; output contains the tone; seek to 0.5 s and the ring resumes from there. Opus
   open/decode result reported in HANDOFF (and to the integrator).
10. `Sources/IDTAPAudio/HANDOFF.md`: what is real, what is stubbed, measured CPU per voice.

## Working rules

- `swift build && swift test --filter IDTAPAudioTests` green before every commit; commit per
  voice / per feature; `git push -u origin pkg/audio` after each.
- Do not touch `Score.swift` except to add fields with defaults; tell the integrator.
- When done or blocked: `SendMessage(to: "idtap-platform-56", ...)` with branch, commit, test
  counts, Opus finding, and any ABI additions.
