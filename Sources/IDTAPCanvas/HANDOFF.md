# HANDOFF — IDTAPCanvas

Written by the `swift-canvas` worker (branch `pkg/canvas`), 2026-09-05 09:20, after merging
main. **The session was paused here by Jon**; see "Where things stand" at the end for exactly
what is finished and what was never started. Everything below is either in the code or in a test; where something is a judgement call
I have said so and said why.

## The one rule this package exists to keep

Nothing on screen translates smoothly. The timeline owns its viewport, is never inside a scroll
view, and redraws synchronously when the viewport changes. Wheel, trackpad, pinch and touch pan
*accumulate* their deltas and fire one discrete step when the accumulation crosses a threshold;
momentum phases are dropped on macOS and there is no deceleration on iPad. Every layer in the
tree — including the ones AppKit and `CAMetalLayer` add for themselves — has its implicit
actions nulled, and every mutation runs inside `CATransaction { setDisableActions(true) }`.

`MotionAuditTests` is the enforcement: it drives the view (scroll, zoom, playhead, gestures) and
fails if any layer holds an animation for any key. The single exception is the dotted playhead,
which animates **opacity only** (the lines never move; they fade where they were drawn) and is
checked separately, including that its layers are retired rather than accumulating.

## What is real

- **`Viewport`** — time × log2 Hz, top-left origin with `logFreqMax` at the top, matching the
  web's `yScale.domain([logMax, logMin])`. Round-trip mapping, an affine transform for cached
  paths, `scrolled(byFraction:)` (the web's `horizontalMoveGraph`, 0.85), anchored `zoomedTime`
  / `zoomedLogFreq`, `centered(onTime:)`, all clamped by `ViewportLimits`. Clamping deliberately
  wins over the zoom anchor at the ends of the piece.
- **Spectrogram** — `SpectrogramRenderer` uploads the uint8 matrix as `R8Unorm` tiles cut at
  16,384 columns (361 × 120,000 = 8 tiles, 41 MB, ~9 ms) and draws one textured quad per visible
  tile. The fragment shader applies `spectrogramWorker.ts`'s intensity LUT
  (`(v/maxVal)^power`) and a 256-entry colormap texture. `scripts/gen-colormaps.mjs` bakes all
  38 d3-scale-chromatic ramps the web app offers into `ColormapTables.generated.swift` as
  base64 RGBA tables (base64 so the Swift compiler never sees a 39,000-element literal).
  `SpectrogramTests` renders offscreen and compares three sample pixels — and a sweep across a
  forced tile seam — with a CPU reference to within 1/255.
- **Transcription** — `DisplayCache` builds one `CGPath` per trajectory in (seconds, log2 Hz)
  plus a 10 s bucket index; `TimelineRenderer` draws sargam lines, melograph, trajectories,
  markers and the block playhead into any `CGContext`. Colours, widths and glyphs follow
  `TranscriptionLayer.vue`: tracks `#204580 #802030 #532080 #428020` (selected `#4089ff
  #ff4060 #a640ff #83ff40`), second string at 70 % of each channel and 2 px instead of 3 px.
- **Markers** — sargam labels use `DisplayMarker.position` (the web's six placements around the
  note, 14 pt, centred both ways); bols 14 pt at 15 pt above; vowels and ending consonants 15 pt
  at 14 pt above, drawn through CoreText so Devanagari and IPA get font fallback instead of
  tofu; plucks are `symbolTriangle(40)` rotated and offset; dampen is the `[` bracket at the
  trajectory end; krintin / hammer-on / hammer-off are the L with an arrowhead, up or down;
  chikari is `symbolX(80)`. `MarkerRenderingTests` checks all of this by drawing one marker on a
  white bitmap and asking where the ink landed.
- **Hit testing** — `TimelineHitTester` rejects by bounds, then tests the cached path stroked at
  10 pt, the same width as the web app's invisible `trajShadow`. Topmost first; hidden tracks
  are unhittable.
- **`TimelineView`** (NSView / UIView) — Metal spectrogram layer, CoreGraphics transcription in
  `draw(_:)`, an overlay layer for the playhead. Block playhead = a one-second rect at 50 %
  alpha at `floor(time)`, moved once per second. Drag handles draw a hollow ghost and only apply
  on release. macOS: wheel, pinch, click, hover, arrow keys, shift-drag rubber band, right-click
  menu. iPad: one finger drags a handle or steps the scroll, two fingers rubber-band, pinch
  zooms, long press opens the menu through `UIEditMenuInteraction` — deliberately not
  `UIContextMenuInteraction`, which lifts and blurs the whole view.
- **Loop region** — `region: (Double, Double)?` draws a translucent wash with solid edges in
  the plot and in the time axis, with a grip at each edge. A drag on `TimeAxisView` always
  selects one; a drag on the timeline background does when `regionMode` is on (shift-drag still
  rubber-bands). Both report through `onRegionChange`, normalised so a backwards drag comes back
  in order. A press that travels less than 3 pt is not a zero-length region: on the axis it
  scrubs, on the timeline it clears. `beginRegionDrag` / `updateRegionDrag` / `endRegionDrag`
  are public so the app can drive a region from a toolbar instead of a drag.
- **Moving a region** — a grab in the middle (`isInsideRegionBody`) drags the whole region,
  ghost-until-release: a dashed outline shows where it would land, the region keeps its length,
  it is clamped inside the piece, and `onRegionChange` fires once on release.
- **Region edges** — either edge can be dragged, from the plot or from the axis, following the
  drag dots' ghost-until-release rule: while the finger is down the committed region stays put
  and a dashed line shows where the edge would land; `onRegionChange` fires once, on release.
  Dragging one edge past the other swaps them rather than collapsing the region, and releasing
  where you started is a no-op. `regionEdge(at:)` returns the nearer edge within
  `effectiveRegionEdgeGrab`.
- **Hover tooltip and legend** — `tooltipText: String?` (multi-line with `\n`) draws a plate in
  a fixed corner, `tooltipCorner`, default `.topTrailing`; `legendText` is a second, pinned
  plate that defaults to the opposite corner (`legendCorner` overrides), so a legend and a
  transient hover string coexist and can never overlap. Neither follows the pointer — that is
  the whole point — and both are CoreGraphics, not layers, so they cannot animate. Clearing one
  leaves the other alone.
- **Draw-mode preview** — `pendingPoints: [SIMDPoint]` draws the shape being built as a static
  dashed polyline with a dot at each point, in `style.previewColor`. It is redrawn when the
  points change and does nothing between changes; one point is a dot, none is nothing.
- **Axes** — `TimeAxisView` and `PitchAxisView` are siblings that read the same viewport in the
  same pass, so they cannot lag the picture. The pitch axis keeps one label per row and lets the
  strongest degree (sa, then pa) win a collision. `TimeAxisView.timeOffset` adds the excerpt's
  start in the original recording to the *labels only* — `idtapTimeAxisTicks` is a pure
  function and is tested — so the axis can read the recording's clock (9:02, 9:12…) while the
  viewport, the playhead and every callback stay in excerpt time.
- **SwiftUI** — `TimelineRepresentable` with a `Viewport` binding and a `TimelineConfiguration`
  carrying everything else, plus `TimeAxisRepresentable` / `PitchAxisRepresentable`. Identity
  checks are cheap fingerprints, never `Equatable` on a 3000-trajectory piece.

## The overview strip

`OverviewStripView` (NSView / UIView, plus `OverviewStripRepresentable`) is the whole piece at a
glance. It is a **cached still**: decimated per-track polylines, phrase divisions and section
starts, and optionally a downsampled spectrogram behind them, rendered once into a `CGImage`
(`thumbnailImage(size:)`) and rebuilt only when the piece, the style, the options or the size
change — never when the viewport moves. On top of it the viewport box **jumps** to wherever the
timeline is, with everything outside dimmed.

A click or tap away from the box calls `onCenterRequest(time)`. A drag on the box follows the
same ghost-until-release rule as everything else here: the box stays where the app put it, a
dashed outline shows where it would land, and one `onCenterRequest` with the centre fires on
release. On iPad a drag that starts off the box grabs it by its centre, so a finger is not asked
to find a small target first. The strip owns no viewport of its own — the app remains the only
thing that moves the timeline.

`SpectrogramThumbnail.makeImage(...)` does the background on the CPU rather than through the
Metal renderer: the strip needs one small still, not a viewport, and this keeps it free of a
device, a drawable and a present. Columns are **max-pooled**, not averaged — a peak that
survives one column of a 30-minute recording is exactly what a thumbnail should show, and there
is a test with a single bright column that a mean would erase. Reads are bounded by the output
size (at most `samplesPerCell` values per output pixel), so 361 × 120,000 down to 900 × 72 takes
32 ms in a debug build regardless of how long the recording is.

## Touch targets (iPad)

Everything a finger has to find is sized from Apple's 44 pt minimum, through pure functions so
both branches are tested from a Mac run: `idtapHandleHitRadius`, `idtapTrajectoryHitWidth`,
`idtapRegionEdgeGrab` (each takes the pointer size, the touch size and `isTouch`), plus
`idtapRecommendedTimeAxisThickness` / `idtapRecommendedPitchAxisThickness`. The view picks its
branch with `usesTouchTargets` (true wherever UIKit is) and exposes the results as
`effectiveHandleHitRadius`, `effectiveTrajectoryHitWidth`, `effectiveRegionEdgeGrab`; the
defaults are `touchHandleRadius` 22, `touchHitWidth` 22, `touchRegionEdgeGrabWidth` 22.

Two consequences worth knowing. Handle hit testing now returns the **nearest** handle rather
than the first in the array — at a 22 pt radius neighbouring drag dots overlap and "first" grabs
the wrong one. And the app should give the time axis a full 44 pt on a touch screen, because it
is draggable (scrub, region, region edges); the pitch axis is only read, so 56 pt is about
legibility rather than reach. `testIPadLayoutLeavesRoomForEverything` checks four iPad layouts
(10.9 and 12.9 landscape, 10.9 portrait, and a half-width split view): the plot keeps > 85 % of
the width and > 90 % of the height, both plates fit inside it without meeting, the edge grab
zones cannot overlap, and a handle target stays under an eighth of the plot height.

## Measured (M4 Max, release, `IDTAP_BENCH=1 swift test -c release --filter DrawingBenchmark`)

Synthetic 30-minute piece: 3000 trajectories × 200 samples, 3938 markers, 1600 × 900 target.

| | |
|---|---|
| cache build (whole piece) | 5.8 ms |
| transcription frame, 30 s window (51 trajectories) | 1.4 ms |
| transcription frame, **5 min window (501 trajectories)** | **6.2 ms** (brief's target: < 8 ms) |
| — of which trajectories / markers / melograph / sargam | 3.6 / 1.3 / 1.0 / 0.01 ms |
| transcription frame, whole 30 minutes at once | 22 ms |
| spectrogram upload, 361 × 120,000 (41 MB, 8 tiles) | 9 ms |
| **spectrogram redraw (any zoom, incl. stepping)** | **0.2 ms** (target: < 4 ms) |

Debug builds are 2–3× slower (the 5-minute frame is ~12 ms); the perf test in `DrawingTests`
prints its number and only fails on an algorithmic regression, never on timing.

Two findings worth keeping, both counter-intuitive and both benchmarked in `DrawingBenchmark`:

1. **Never merge curves into one `CGPath`.** Stroking cost is superlinear in path size: 100,000
   points as one path took 5.2 s, the same points as 500 separate strokes took 11 ms. The
   melograph was doing exactly this until 07:40 and cost 8.9 ms a frame; per-chunk stroking made
   it 1.0 ms. Colour and width changes are cheap by comparison, so trajectories are grouped by
   style but stroked one at a time.
2. **Decimation is a per-column min/max envelope**, not a distance threshold. A trajectory
   squeezed into three points of width keeps only the top and bottom sample per 0.75 pt column —
   the audio-waveform trick — which fills the same pixels from six points instead of two hundred.
   Zoomed in (one sample per column) it keeps every point exactly. This is what took the
   5-minute frame from 31 ms to 3.6 ms. `DecimationTests` pins both halves of that behaviour.

## Decisions I made without asking

- **The Metal shader is a Swift string compiled at load** (~30 ms once per process), not a
  `.metal` file, because adding Metal sources means editing `Package.swift`, which is the
  integrator's file. If a metallib appears later, only `SpectrogramRenderer.pipeline(for:)`
  changes.
- **`scripts/gen-colormaps.mjs` borrows d3 from the read-only reference checkout** (override
  with `D3_SCALE_CHROMATIC=`). The generated file is committed; the script only needs re-running
  if the `CMap` list changes.
- **Sargam letters inside the plot are off by default** (`DisplayOptions.inlineSargamLineLabels`)
  because `PitchAxisView` already names every line and drawing both gave every line two names.
- **Selection colour for glyphs comes from `DisplayMarker.trajectoryID`** (added on main by the
  integrator). Glyphs use the selected track colour; phoneme labels keep the black fill and take
  the selection colour as a stroke, which is what `renderVowel` does. A marker with no
  `trajectoryID` — a meter pulse, a phrase division — never changes colour.
- **Melograph values are converted defensively**: a `lf` above 20 is treated as Hz and
  `log2`'d, so either form of `MelographData` draws.
- **iPad rubber band replaces the selection** rather than adding to it (there is no command
  key); the app can offer a union toggle.

## Verified, and not

- `swift build && swift test --filter IDTAPCanvasTests`: **104 tests, 0 failures** (2 benchmarks
  skipped unless `IDTAP_BENCH=1`). Timings unchanged by the region, tooltip, legend and preview
  work — all of them are a handful of fills per frame, and they repaint only the CoreGraphics
  pass (`redrawContentsPublic()`), never the spectrogram.
- **iOS**: the iOS *platform* is not installed (`xcodebuild -destination 'generic/platform=iOS'`
  fails), but the iOS 26.5 SDK is, so `bash scripts/typecheck-ios.sh` typechecks the whole
  package — the `canImport(UIKit)` half included — against it. It passes. I proved the check
  actually covers that branch by planting a type error inside a UIKit-only method and watching
  it fail. Nothing has *run* on an iPad or the simulator.
- **Snapshots** (`IDTAP_SNAPSHOT_DIR=… swift test --filter SnapshotTests`, path printed):
  `timeline-scene.png` — synthetic spectrogram, melograph, two tracks of trajectories with a
  selection, one of every marker kind including Devanagari and IPA, a loop region, a hover
  tooltip, the block playhead, and a time axis reading real time (an excerpt 8:32 into its
  recording);
  `ipad-scene.png` — the same package at 1180 × 820 with the touch metrics: region grips, an
  edge ghost mid-drag, the preview polyline, both plates, and the axes at their recommended
  touch thicknesses;
  `timeline-scene-stepped.png` — the same scene one 0.85 step later, to see that everything
  moves in register; `colormaps.png` — all 38 ramps to compare against d3 by eye.

## What I would do next

- Real data: everything here has been driven by synthetic fixtures. The first real transcription
  will decide whether the label placements collide in practice (the web app has no collision
  handling either) and whether trajectory sampling density from Core needs a cap.
- The whole-piece overview at 22 ms is the slowest frame; if that view matters, cache a
  pre-decimated overview polyline per trajectory instead of re-decimating every frame.
- `PitchAxisView` falls back to octave ticks in Hz when the piece has no sargam lines; the web
  app has a richer axis (pitch class, western pitch, solfege) that `DisplayMarker`/`SargamLine`
  cannot express yet.
- Selection rendering is a colour change only, which is also all the web app does.
- Deliberate differences from TranscriptionLayer.vue found by the 2026-09-09 audit and kept:
  meter pulses are bottom ticks scaled by layer (web: full-height lines, width by layer, capped
  at `maxMetricLayer`); phrase divisions are thin dashed grey with a separate solid line for a
  section start (web: solid 2 px / 4 px in the track colour, none at t = 0); the krintin family
  gets a start tick the web lacks. Hit-testing differs in priority: here the curve beats a
  chikari drawn on it and a label marker is a target at its anchor (web: DOM order puts the
  chikari on top and labels deselect), and meter pulses are targets in every mode (web: only
  in Meter mode, ±3 px). Drag-dot hit radius is 8 pt (web ±4 px).
- Nothing has run on an iPad. The touch metrics are arithmetic and the UIKit paths are
  compiler-checked; the first real session will decide whether 22 pt is generous or mean, and
  whether one finger for both scrolling and handle dragging is the right split.
- The draw-mode preview has no snapping. If the app wants points to land on sargam lines or
  meter pulses, that is the app's arithmetic before it sets `pendingPoints` — the canvas draws
  what it is given.
- A region still cannot be moved as a whole (only its edges). A grab in the middle could shift
  both edges together; it would use the same ghost.

## Where things stand (paused 2026-09-05 09:20)

Finished, merged-ready and pushed on `pkg/canvas`:

- Moving a region as a whole by its middle, ghost-until-release, with tests and a motion audit.
- `OverviewStripView` + `OverviewStripRepresentable` + `SpectrogramThumbnail`, with tests
  covering the box geometry, the click-to-centre and drag-to-centre paths, thumbnail caching,
  the max-pooling, and a motion audit that drives the viewport across the whole piece and then
  drags the box.
- `sectionStart` drawn distinctly from `phraseDivision` (heavier, solid, named, label flipping
  at the right edge) and `DisplayOptions.glyphMarkers` so the strip can suppress per-note glyphs.

Not started, and deliberately not begun when the pause came:

- No snapshot PNG of the strip. `SnapshotTests` still writes `timeline-scene.png`,
  `timeline-scene-stepped.png`, `ipad-scene.png` and `colormaps.png`; a strip scene would be a
  few lines in the same style, using `drawStrip(in:flipped:rect:)`.
- The strip has not been measured in release, only the 32 ms debug thumbnail figure above.
- The strip draws no playhead. A one-pixel mark at the current time would be a natural addition
  and would not move anything (it would jump like the block playhead).
