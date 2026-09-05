# HANDOFF — IDTAPDSP + IDTAPAudio

Written by the integrator (2026-09-05 04:20) from the merged code and its tests; the audio
worker's own notes were never written because its session hit the account limit.

## What is real

- `idtap_dsp.h` C ABI, implemented in `src/engine.cpp`: one render callback, 32-musical-frame
  sub-blocks anchored to musical time (render is bit-identical regardless of buffer size),
  SPSC command queue control→audio, retired-program queue audio→control, relaxed atomics for
  gains/speed/transposition. Zero allocations in `render` (RealtimeSafetyTests).
- Voices under `src/voices/`: Karplus-Strong with fractional delay (`ks`), 4-string chikari,
  bowed sarangi waveguide, Klatt vocal with the web's vowel formant table (`vowels.cpp`),
  woodblock metronome, sine tuning drones; pink-noise exciter (`exciter.h`); audition voices.
- Recording: `RecordingRing` (64 × 1024-frame chunks, positions carried per chunk) fed by
  `RecordingStreamer.swift` (AVAudioFile → AVAudioConverter to 48 kHz interleaved stereo on an
  I/O thread, honouring `wanted_position` after seeks; excerpt offset/length supported).
  AVAudioFile opens Ogg Opus natively on macOS 26.
- Time-stretch/pitch-shift: Signalsmith Stretch vendored in `src/stretch` (MIT; licenses in
  `../licenses`), `presetCheaper` with split computation, primed with `outputSeek` on every
  seek/loop wrap; bypassed at unity speed and zero transposition. StretchTests pin behaviour.
- `AudioEngine.swift`: facade + AVAudioEngine/AVAudioSourceNode device output, `loadRecording`,
  `renderOffline`, `renderRaw` for tests.

## Not done / worth doing

- CPU per voice was never measured; the render is comfortably real-time on M-series in debug
  builds but no numbers exist.
- Klatt: only f1–f3/b1–b3 and flutter are driven; the 300 ms formant ramp at note start is
  implemented per Synths.vue but unverified by ear.
- Dampen handling (cutoff dip) exists for KS; hammer-on/off and slide use burst amplitudes
  only, as the web does.
- `idtap_engine_recording_clear` while stretched leaves `stretchActive` stale until the next
  seek; harmless because `recordingLength == 0` short-circuits.
- No synth-conformance harness against the web's OfflineAudioContext yet (PLAN.md idea).
