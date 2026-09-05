# Brief: IDTAPCanvas (fleet session `swift-canvas`, branch `pkg/canvas`)

You own `Sources/IDTAPCanvas` and `Tests/IDTAPCanvasTests` in the worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/canvas`. Read `PLAN.md` first, especially
non-negotiable 2. Do not edit other packages. `Canvas.swift` declares the data types the
integrator will feed you; keep them (add fields with defaults if needed, say so in HANDOFF).

## Goal

A timeline view for macOS (NSView) and iPadOS (UIView) that draws a transcription over a
spectrogram and melograph with **no smooth positional motion**, synchronously, from a viewport
it owns. Jon has vestibular migraine; a sliding playhead or momentum scroll is a health issue.
Opacity fades are acceptable.

## Reference (read-only)

- `idtap-platform/src/comps/editor/renderer/TranscriptionLayer.vue` (8k lines). Relevant:
  `renderMelodicCurve` (~2283), `renderSargam`, `renderPlucks`, `renderDampener`,
  `renderKrintin`, `renderChikari`, `renderVowel`, `renderEndingConsonant`, `renderBol`,
  `renderPhraseDiv`, `renderMeter`, the playhead template at the top (block: a rect of width
  `xScale(1)` (one second) at 50 % opacity, moved once per second; dotted: per-frame fading
  vertical lines), `updatePlayheadPosition`, `horizontalMoveGraph`.
- `idtap-platform/src/comps/editor/Renderer.vue` — the y scale is linear in log2(Hz)
  (`yScale.domain([logMax, logMin])`), x is linear in seconds; axes `XAxis.vue`, `YAxis.vue`.
- `idtap-platform/src/ts/workers/spectrogramWorker.ts` — the matrix: uint8, `rows = 361`
  (72 bins/octave × 5 octaves + 1) spanning log2(75)…log2(2400) with the TOP row the highest
  frequency (the Python `flipud`), `cols` = time columns spanning the recording; the worker
  crops rows to the visible pitch range, bilinearly scales, applies an intensity LUT
  (`power`) and a d3 colormap LUT (`d3-scale-chromatic` names, default Viridis). Colormap
  names are in `shared/types.ts` `CMap`.
- `MelographLayer.vue` — chunks of Hz values at `time_increment` from each chunk start;
  drawn as monotone curves in log2.
- `idtap-platform/src/js/motionPrefs.ts` and the `PlayheadAnimations` enum.

## Design (do it this way)

- **`TimelineView`** = one platform view hosting CALayers, bottom to top:
  1. `SpectrogramLayer`: `CAMetalLayer` with an MTKView-free custom render (or `MTKView`
     with `isPaused = true`, `enableSetNeedsDisplay = true`; never a display link). Upload the
     uint8 matrix as `R8Unorm` textures tiled at 16,384 columns; fragment shader maps the
     viewport (time × log2 Hz) into texture coords, applies intensity `pow` and a 256-entry
     colormap texture. Ship Viridis, Magma, Inferno, Plasma, Cividis, Greys, and the rest of the
     d3 sequential set as 256×RGBA tables generated at build time into a Swift file (write a
     small generator script in `scripts/` that samples d3's formulas — or hardcode the
     well-known Viridis/Magma/Inferno/Plasma 256-entry tables from matplotlib, which are
     identical to d3's).
  2. `MelographLayer`: CAShapeLayer or draw-in-`draw(_:)`; polylines in viewport space.
  3. `TranscriptionLayer`: `draw(_:)` with CoreGraphics; one cached `CGPath` per trajectory in
     (seconds, log2 Hz) space, drawn through the viewport's affine transform; per-track colours
     (web: `#204580 #802030 #532080 #428020`, selected `#4089ff #ff4060 #a640ff #83ff40`);
     second string thinner and lighter; sargam lines (sa strongest, pa next); markers: pluck
     dots, dampen glyph, krintin ticks, chikari marks, phrase-division verticals, section
     starts, meter pulses by layer, sargam labels, vowels/consonants/bols as text (CoreText;
     Devanagari and IPA must render).
  4. `OverlayLayer`: playhead and selection. Playhead styles: `.block` = one-second-wide rect
     at 50 % alpha positioned at `floor(time)`; `.dotted` = vertical lines created every
     `dotInterval` that fade out over ~1 s (fade = opacity only); `.none`.
  5. Axes: `TimeAxisView` and `PitchAxisView` siblings that read the same `Viewport` and draw
     in the same pass (no throttling, no mirroring).
- **Viewport ownership**: the view holds `viewport` and exposes `stepScroll(fraction:)`
  (moves by a fraction of the visible span, default 0.85 like `horizontalMoveGraph`),
  `stepScrollVertical`, `zoom(byFactor:around:)`, `centerOn(time:)`, `setPlayhead(time:)`.
  Wheel/trackpad and touch pan gestures ACCUMULATE deltas and fire a step only when the
  accumulated delta crosses a threshold; no momentum, no bounce, no per-event translation.
  Wrap every layer mutation in `CATransaction.begin(); setDisableActions(true); … commit()`.
  Also set `layer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
  "opacity": NSNull()]` on every layer you create so a stray implicit animation cannot happen.
- **Never** put the view inside `NSScrollView`/`UIScrollView`; draw only the visible range.
- **Hit testing**: `trajectory(at point:)` using `CGPath.copy(strokingWithWidth: 10)` and
  `contains`; `marker(at:)`. Expose callbacks `onTrajectoryClick`, `onBackgroundClick(time,
  logFreq)`, `onHover` (mac).
- **SwiftUI wrapper**: `TimelineRepresentable` (`NSViewRepresentable` / `UIViewRepresentable`)
  taking bindings for viewport, display piece, spectrogram, melograph, playhead time/style,
  colormap, intensity, visibility toggles (spectrogram, melograph, sargam lines, labels,
  phonemes, meter, phrase divs).
- **Performance targets**: draw a 5-minute window of a 3000-trajectory piece in < 8 ms;
  spectrogram pan/zoom redraw < 4 ms on M-series; a 361 × 120,000 matrix fits in memory as
  eight R8 tiles (~44 MB) — verify on the iPad simulator if one is installed, else on the Mac.

## Deliverables and acceptance (tests in `Tests/IDTAPCanvasTests`)

1. Viewport math tests: time↔x and logFreq↔y round-trip; `stepScroll` clamps to [0,
   duration]; `zoom` keeps the anchor fixed.
2. Spectrogram tiling: a synthetic 361 × 40,000 matrix splits into tiles with correct column
   offsets; shader-independent CPU reference for one pixel (crop + intensity + colormap) equals
   the GPU result within 1/255 for three sample points (render to an offscreen texture).
3. Path cache: building `CGPath`s for 3000 synthetic trajectories (a sine in log2 space,
   200 points each) and drawing a window offscreen into a `CGContext` in < 8 ms averaged
   (measure with `XCTMeasure` and report; do not fail the test on timing in CI).
4. Hit testing: click on a trajectory's midpoint returns it; click 20 px away returns nil.
5. Motion audit test: instantiate the view, mutate viewport/playhead, and assert
   `layer.animation(forKey:)` is nil for every layer and every key after `CATransaction.flush()`.
6. A demo app is NOT your job, but `Tests/IDTAPCanvasTests/Snapshot/` should write a PNG of a
   synthetic scene (spectrogram gradient + a few trajectories + block playhead) to the scratch
   directory so the integrator can look at it; print the path.
7. `Sources/IDTAPCanvas/HANDOFF.md`: what is real, the measured timings, what is stubbed.

## Working rules

- `swift build && swift test --filter IDTAPCanvasTests` green before every commit; commit per
  layer; `git push -u origin pkg/canvas` after each.
- macOS first; guard UIKit paths with `#if canImport(UIKit)` and keep them compiling
  (`swift build` only builds macOS; add `xcodebuild -scheme IDTAPCanvas -destination
  'generic/platform=iOS' build` as a check if an iOS SDK is present, else note it).
- When done or blocked: `SendMessage(to: "idtap-platform-56", ...)` with branch, commit, test
  counts, and the snapshot PNG path.
