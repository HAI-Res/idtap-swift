# HANDOFF — IDTAPCanvas

Written by the integrator (2026-09-05 04:20) from the merged code; the canvas worker's session
hit the account limit before writing its own notes.

## What is real

- `Viewport` (time × log2 Hz) with round-trip mapping, clamped quantised step scroll and
  anchored zoom (`Viewport.swift`, `ViewportLimits`).
- `SpectrogramRenderer` + `SpectrogramShaders`: R8Unorm tiles at 16,384 columns, colormap
  LUT textures from `ColormapTables.generated.swift` (the d3 sequential set), intensity power;
  shader output matches a CPU reference within 1/255 (tests).
- `TimelineRenderer` + `DisplayCache`: cached CGPaths per trajectory with per-column envelope
  decimation, sargam lines, markers, melograph; `HitTesting` via stroked-path containment.
- `TimelineView` (NSView/UIView): owns the viewport, never in a scroll view, gestures
  accumulate and step; every layer gets `noImplicitActions`, and a sweep in `layoutLayers` /
  `updatePlayhead` / `rebuildPlayhead` catches platform-inserted layers (that fixed the
  motion audit's "ContentLayer" failures). Block playhead = one-second rect at 50 % alpha;
  dotted = opacity-only fades.
- `TimelineRepresentable`, `TimeAxisRepresentable`, `PitchAxisRepresentable` for SwiftUI;
  `TimelineConfiguration` carries everything the app binds.
- `DisplayMarker.position` (added by the integrator) carries the web's six-way sargam label
  placement; the renderer does not yet use it.

## Not done / worth doing

- Use `DisplayMarker.position` in label placement; render `krintin`, `bol`, `vowel`,
  `consonant` glyphs the way TranscriptionLayer.vue does (Core now emits them).
- Snapshot PNG test for a synthetic scene (brief item 6) was not written.
- Measured draw timings (brief item 3) were not recorded.
- iOS build unverified (no iOS platform installed on the build Mac).
