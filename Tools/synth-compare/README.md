# Comparing the synthesised voice with the recording

`swift build -c release --product IDTAPRender` gives a command-line renderer:

    .build/release/IDTAPRender PIECE.json OUT.wav [--voice PRESET.voice.json] [--to SECONDS]

Two scripts score a render against the separated voice of the same recording (Python with numpy, scipy, soundfile):

- `clicks.py SYNTH.wav STEM.wav PIECE.json`: clicks per minute in each (sample jumps far above the surrounding
  20 ms), where the synth's fall in the score, and the spectral shape difference by band.
- `env.py SYNTH.wav STEM.wav PIECE.json`: median level and high-frequency level from 100 ms before to 200 ms after
  each syllable start, by consonant class (Hindi onset keys), synth against original. This is what the consonant
  timings and depths in `klatt.cpp` were set from (Babul Mora, 2026-11-23).
