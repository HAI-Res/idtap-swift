import CoreGraphics
import ImageIO
import Metal
import XCTest
@testable import IDTAPCanvas

/// Writes a PNG of a synthetic scene so a human (the integrator, Jon) can look at what the
/// package actually draws. Not a golden-image comparison — nothing here fails on pixels — the
/// point is a picture on disk and its path in the test log.
final class SnapshotTests: XCTestCase {

    /// A synthetic constant-Q matrix: a fundamental that wanders plus three harmonics and a
    /// noise floor, so the colormap and the intensity curve have something to show.
    private func makeSpectrogramScene(rows: Int = 361, cols: Int = 2400, duration: Double) -> SpectrogramData {
        let logMin = log2(75.0), logMax = log2(2400.0)
        var bytes = [UInt8](repeating: 0, count: rows * cols)
        for c in 0..<cols {
            let u = Double(c) / Double(cols - 1)
            let fundamental = log2(180.0) + 0.35 * sin(u * 9) + 0.12 * sin(u * 41)
            for h in 1...4 {
                let lf = fundamental + log2(Double(h))
                guard lf <= logMax else { continue }
                let row = Int((logMax - lf) / (logMax - logMin) * Double(rows - 1))
                let peak = 235.0 / Double(h)
                for d in -4...4 {
                    let r = row + d
                    guard r >= 0, r < rows else { continue }
                    let v = peak * exp(-Double(d * d) / 6)
                    let i = r * cols + c
                    bytes[i] = UInt8(min(255, Double(bytes[i]) + v))
                }
            }
            for r in stride(from: 0, to: rows, by: 1) {
                let i = r * cols + c
                let floorNoise = 18.0 * (0.5 + 0.5 * sin(Double(r) * 12.9898 + Double(c) * 78.233))
                bytes[i] = UInt8(min(255, Double(bytes[i]) + floorNoise))
            }
        }
        return SpectrogramData(rows: rows, cols: cols, bytes: Data(bytes),
                               logFreqMin: logMin, logFreqMax: logMax, duration: duration)
    }

    private func spectrogramImage(_ data: SpectrogramData, viewport: Viewport,
                                  shading: SpectrogramShading, width: Int, height: Int) -> CGImage? {
        guard let renderer = SpectrogramRenderer() else { return nil }
        renderer.setData(data)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                            width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let target = renderer.device.makeTexture(descriptor: desc),
              renderer.render(into: target, viewport: viewport, shading: shading) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            target.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                          CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    /// One of every marker kind laid along the visible window, so the PNG shows the glyphs and
    /// the label placements next to real curves — including Devanagari and IPA, which are the
    /// ones most likely to come out as empty boxes if the font fallback ever breaks.
    private func markerShowcase(piece: DisplayPiece, from: Double, to: Double) -> [DisplayMarker] {
        let sargam = ["S", "R", "G", "m", "P", "D", "N"]
        let phonemes = ["आ", "ऋ", "ɑː", "eː", "a", "i"]
        let bols = ["dha", "ge", "na", "tin"]
        var out: [DisplayMarker] = []
        let visible = piece.trajectories.filter { ($0.points.first?.t ?? 0) >= from && ($0.points.first?.t ?? 0) <= to }
        for (i, traj) in visible.enumerated() {
            guard let first = traj.points.first, let last = traj.points.last else { continue }
            let mid = traj.points[traj.points.count / 2]
            switch i % 6 {
            case 0:
                out.append(DisplayMarker(kind: .sargamLabel, time: mid.t, logFreq: mid.lf,
                                         text: sargam[i % sargam.count], layer: traj.track,
                                         position: i % 6, trajectoryID: traj.id))
                out.append(DisplayMarker(kind: .pluck, time: first.t, logFreq: first.lf,
                                         layer: traj.track, trajectoryID: traj.id))
            case 1:
                out.append(DisplayMarker(kind: .vowel, time: mid.t, logFreq: mid.lf,
                                         text: phonemes[i % phonemes.count], layer: traj.track,
                                         trajectoryID: traj.id))
            case 2:
                out.append(DisplayMarker(kind: .bol, time: mid.t, logFreq: mid.lf,
                                         text: bols[i % bols.count], layer: traj.track))
                out.append(DisplayMarker(kind: .dampen, time: last.t, logFreq: last.lf, layer: traj.track))
            case 3:
                out.append(DisplayMarker(kind: .hammerOn, time: mid.t, logFreq: mid.lf, layer: traj.track))
            case 4:
                out.append(DisplayMarker(kind: .hammerOff, time: mid.t, logFreq: mid.lf, layer: traj.track))
            default:
                out.append(DisplayMarker(kind: .chikari, time: first.t, logFreq: first.lf - 0.6,
                                         layer: traj.track))
                out.append(DisplayMarker(kind: .consonant, time: last.t, logFreq: last.lf,
                                         text: "k", layer: traj.track))
            }
        }
        return out
    }

    func testWritesASyntheticScenePNG() throws {
        let duration = 240.0
        var piece = makeSyntheticPiece(count: 260, pointsPer: 120, duration: duration, tracks: 2)
        piece.markers.append(contentsOf: markerShowcase(piece: piece, from: 31, to: 74))
        let cache = DisplayCache(piece: piece)
        let spectrogram = makeSpectrogramScene(duration: duration)
        let viewport = Viewport(timeStart: 30, timeEnd: 75,
                                logFreqMin: log2(110), logFreqMax: log2(1000))

        let axisWidth: CGFloat = 52, axisHeight: CGFloat = 26
        let width = 1600, height = 760
        let plot = CGRect(x: axisWidth, y: axisHeight,
                          width: CGFloat(width) - axisWidth, height: CGFloat(height) - axisHeight)
        let ctx = makeBitmapContext(width: width, height: height)

        var style = CanvasStyle.dark
        style.background = CGColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1)
        ctx.setFillColor(style.background)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))

        // 1. spectrogram (Metal, offscreen)
        let shading = SpectrogramShading(power: 0.85, maxValue: Double(spectrogram.maxValue()),
                                         colormap: .magma)
        if let image = spectrogramImage(spectrogram, viewport: viewport, shading: shading,
                                        width: Int(plot.width), height: Int(plot.height)) {
            ctx.draw(image, in: plot)
        } else {
            print("[snapshot] no Metal device — the spectrogram band is empty")
        }

        // 2. melograph + transcription + markers
        var renderer = TimelineRenderer(style: style, flipped: false)
        renderer.options.phonemes = true
        renderer.draw(in: ctx, rect: plot, viewport: viewport, cache: cache,
                      melograph: makeSyntheticMelograph(duration: duration, chunks: 60),
                      selection: [piece.trajectories[70].id, piece.trajectories[71].id])

        // 3. loop region, block playhead and a hover tooltip
        renderer.drawRegion(in: ctx, rect: plot, viewport: viewport, region: 44...58)
        renderer.drawBlockPlayhead(in: ctx, rect: plot, viewport: viewport, time: 52.4)
        let tooltip = "G (shuddh) · track 1\n0:47.2 · 293 Hz"
        let size = renderer.tooltipSize(tooltip)
        renderer.drawTooltip(tooltip, in: ctx,
                             rect: CGRect(x: plot.maxX - 8 - size.width,
                                          y: plot.maxY - 8 - size.height,   // the view's .topTrailing
                                          width: size.width, height: size.height))

        // 4. axes, drawn in the same pass from the same viewport
        let timeAxis = TimeAxisView(frame: CGRect(x: 0, y: 0, width: plot.width, height: axisHeight))
        timeAxis.style = style
        timeAxis.region = (44, 58)
        timeAxis.timeOffset = 512          // an excerpt starting 8:32 into the recording
        timeAxis.viewport = viewport
        timeAxis.drawAxis(in: ctx, flipped: false,
                          rect: CGRect(x: axisWidth, y: 0, width: plot.width, height: axisHeight))
        let pitchAxis = PitchAxisView(frame: CGRect(x: 0, y: 0, width: axisWidth, height: plot.height))
        pitchAxis.style = style
        pitchAxis.sargamLines = piece.sargamLines
        pitchAxis.viewport = viewport
        pitchAxis.drawAxis(in: ctx, flipped: false,
                           rect: CGRect(x: 0, y: axisHeight, width: axisWidth, height: plot.height))

        let image = try XCTUnwrap(ctx.makeImage())
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let url = snapshotDirectory.appendingPathComponent("timeline-scene.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        print("[snapshot] timeline scene: \(url.path)")

        // A second frame one step to the right, so the integrator can see that a step scroll
        // moves the picture by a whole quantum and redraws everything in register.
        let stepped = viewport.scrolled(byFraction: 0.85, limits: ViewportLimits(duration: duration))
        ctx.setFillColor(style.background)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        if let image = spectrogramImage(spectrogram, viewport: stepped, shading: shading,
                                        width: Int(plot.width), height: Int(plot.height)) {
            ctx.draw(image, in: plot)
        }
        renderer.draw(in: ctx, rect: plot, viewport: stepped, cache: cache,
                      melograph: makeSyntheticMelograph(duration: duration, chunks: 60))
        renderer.drawBlockPlayhead(in: ctx, rect: plot, viewport: stepped, time: 90.0)
        timeAxis.viewport = stepped
        timeAxis.drawAxis(in: ctx, flipped: false,
                          rect: CGRect(x: axisWidth, y: 0, width: plot.width, height: axisHeight))
        pitchAxis.viewport = stepped
        pitchAxis.drawAxis(in: ctx, flipped: false,
                           rect: CGRect(x: 0, y: axisHeight, width: axisWidth, height: plot.height))
        let steppedImage = try XCTUnwrap(ctx.makeImage())
        let steppedURL = snapshotDirectory.appendingPathComponent("timeline-scene-stepped.png")
        let dest2 = try XCTUnwrap(CGImageDestinationCreateWithURL(steppedURL as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest2, steppedImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest2))
        print("[snapshot] one step scroll later: \(steppedURL.path)")
    }

    /// The iPad layout at touch metrics, with the pieces a finger has to find: region grips and
    /// an edge ghost mid-drag, a drag handle, the pinned legend beside the hover plate, and a
    /// draw-mode preview. Arithmetic and pixels only — nothing has run on a device.
    func testWritesAnIPadScenePNG() throws {
        let duration = 240.0
        var piece = makeSyntheticPiece(count: 120, pointsPer: 120, duration: duration, tracks: 2)
        piece.markers.append(contentsOf: markerShowcase(piece: piece, from: 40, to: 70))
        let cache = DisplayCache(piece: piece)
        let viewport = Viewport(timeStart: 40, timeEnd: 70, logFreqMin: log2(110), logFreqMax: log2(1000))

        let screen = CGSize(width: 1180, height: 820)          // iPad 10.9, landscape
        let axisWidth = idtapRecommendedPitchAxisThickness(isTouch: true)
        let axisHeight = idtapRecommendedTimeAxisThickness(isTouch: true)
        let plot = CGRect(x: axisWidth, y: axisHeight,
                          width: screen.width - axisWidth, height: screen.height - axisHeight)
        let ctx = makeBitmapContext(width: Int(screen.width), height: Int(screen.height))
        let style = CanvasStyle.dark
        ctx.setFillColor(style.background)
        ctx.fill(CGRect(origin: .zero, size: screen))

        let spectrogram = makeSpectrogramScene(cols: 1600, duration: duration)
        let shading = SpectrogramShading(power: 0.85, maxValue: Double(spectrogram.maxValue()), colormap: .cividis)
        if let image = spectrogramImage(spectrogram, viewport: viewport, shading: shading,
                                        width: Int(plot.width), height: Int(plot.height)) {
            ctx.draw(image, in: plot)
        }

        var renderer = TimelineRenderer(style: style, flipped: false)
        renderer.options.phonemes = true
        let region = 48.0...61.0
        renderer.draw(in: ctx, rect: plot, viewport: viewport, cache: cache,
                      melograph: makeSyntheticMelograph(duration: duration, chunks: 60),
                      selection: [piece.trajectories[30].id], region: region)
        renderer.drawRegionGrips(in: ctx, rect: plot, viewport: viewport, region: region)
        renderer.drawRegionEdgeGhost(in: ctx, rect: plot, viewport: viewport, time: 64.5)
        renderer.drawPendingPolyline(in: ctx, rect: plot, viewport: viewport, points: (0..<7).map {
            SIMDPoint(t: 42 + Double($0) * 0.7, lf: log2(230) + 0.18 * sin(Double($0) * 0.9))
        })
        renderer.drawBlockPlayhead(in: ctx, rect: plot, viewport: viewport, time: 55.3)

        // Both plates, at the corners the view would put them.
        let hover = "G (shuddh) · track 1\n0:55.3 · 293 Hz"
        let legend = "S = sa   P = pa\nregion 0:48–1:01 · 13.0 s"
        for (text, topRight) in [(hover, true), (legend, false)] {
            let size = renderer.tooltipSize(text)
            let x = topRight ? plot.maxX - 8 - size.width : plot.minX + 8
            let y = topRight ? plot.maxY - 8 - size.height : plot.minY + 8
            renderer.drawTooltip(text, in: ctx, rect: CGRect(x: x, y: y, width: size.width, height: size.height))
        }

        let timeAxis = TimeAxisView(frame: CGRect(x: 0, y: 0, width: plot.width, height: axisHeight))
        timeAxis.style = style
        timeAxis.onRegionChange = { _ in }        // so the axis draws its grips
        timeAxis.region = (region.lowerBound, region.upperBound)
        timeAxis.timeOffset = 512
        timeAxis.viewport = viewport
        timeAxis.drawAxis(in: ctx, flipped: false,
                          rect: CGRect(x: axisWidth, y: 0, width: plot.width, height: axisHeight))
        let pitchAxis = PitchAxisView(frame: CGRect(x: 0, y: 0, width: axisWidth, height: plot.height))
        pitchAxis.style = style
        pitchAxis.sargamLines = piece.sargamLines
        pitchAxis.viewport = viewport
        pitchAxis.drawAxis(in: ctx, flipped: false,
                           rect: CGRect(x: 0, y: axisHeight, width: axisWidth, height: plot.height))

        let image = try XCTUnwrap(ctx.makeImage())
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let url = snapshotDirectory.appendingPathComponent("ipad-scene.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        print("[snapshot] iPad layout (1180x820, touch metrics): \(url.path)")
    }

    /// A strip of every colormap, so the shipped tables can be eyeballed against d3's.
    func testWritesAColormapSheet() throws {
        let maps = Colormap.allCases
        let swatchHeight = 22, width = 512
        let height = swatchHeight * maps.count
        let ctx = makeBitmapContext(width: width, height: height)
        for (i, map) in maps.enumerated() {
            let y = height - (i + 1) * swatchHeight
            for x in 0..<width {
                let c = map.rgba(at: Double(x) / Double(width - 1))
                ctx.setFillColor(CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                                         blue: CGFloat(c.b) / 255, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 1, height: swatchHeight))
            }
            let renderer = TimelineRenderer(flipped: false)
            renderer.drawText(map.rawValue, in: ctx,
                              at: CGPoint(x: 8, y: CGFloat(height - y - swatchHeight / 2 - 4)),
                              size: 11, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9),
                              anchor: .leftBaseline)
        }
        let image = try XCTUnwrap(ctx.makeImage())
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        let url = snapshotDirectory.appendingPathComponent("colormaps.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        print("[snapshot] colormap sheet: \(url.path)")
    }
}
