import Foundation
import Metal
import XCTest
@testable import IDTAPCanvas

/// Deterministic synthetic matrix: a diagonal ramp plus a couple of bands, so bilinear
/// interpolation actually has something to interpolate.
func makeMatrix(rows: Int, cols: Int, duration: Double = 300) -> SpectrogramData {
    var bytes = [UInt8](repeating: 0, count: rows * cols)
    for r in 0..<rows {
        for c in 0..<cols {
            let v = (r * 7 + c * 3) % 256
            bytes[r * cols + c] = UInt8(v)
        }
    }
    return SpectrogramData(rows: rows, cols: cols, bytes: Data(bytes),
                           logFreqMin: log2(75), logFreqMax: log2(2400), duration: duration)
}

final class SpectrogramTilingTests: XCTestCase {

    func testTilingOf361x40000() {
        let tiles = SpectrogramTiling.tiles(cols: 40_000, rows: 361)
        XCTAssertEqual(tiles.count, 3)
        XCTAssertEqual(tiles.map(\.columnOffset), [0, 16_384, 32_768])
        XCTAssertEqual(tiles.map(\.columnCount), [16_384, 16_384, 7_232])
        XCTAssertEqual(tiles.map(\.rows), [361, 361, 361])
        XCTAssertEqual(tiles.last!.columnEnd, 40_000)
        // Every column belongs to exactly one tile, in order, with no gap.
        var next = 0
        for t in tiles { XCTAssertEqual(t.columnOffset, next); next = t.columnEnd }
    }

    func testTilingEdgeCases() {
        XCTAssertEqual(SpectrogramTiling.tiles(cols: 0, rows: 361).count, 0)
        XCTAssertEqual(SpectrogramTiling.tiles(cols: 16_384, rows: 361).count, 1)
        XCTAssertEqual(SpectrogramTiling.tiles(cols: 16_385, rows: 361).map(\.columnCount), [16_384, 1])
    }

    func testTileBytesCarryTheRightColumns() {
        let data = makeMatrix(rows: 8, cols: 100)
        let tiles = SpectrogramTiling.tiles(cols: 100, rows: 8, maxColumns: 30)
        XCTAssertEqual(tiles.map(\.columnCount), [30, 30, 30, 10])
        for tile in tiles {
            let bytes = SpectrogramTiling.tileBytes(data, tile: tile)
            XCTAssertEqual(bytes.count, tile.rows * tile.columnCount)
            for r in 0..<tile.rows {
                for c in 0..<tile.columnCount {
                    XCTAssertEqual(bytes[r * tile.columnCount + c],
                                   data.value(row: r, column: tile.columnOffset + c))
                }
            }
        }
    }

    func testMemoryFootprintOfAThirtyMinuteMatrix() {
        // 361 × 120,000 must fit as a handful of R8 tiles (the brief's ~44 MB budget).
        let tiles = SpectrogramTiling.tiles(cols: 120_000, rows: 361)
        let bytes = tiles.reduce(0) { $0 + $1.rows * $1.columnCount }
        XCTAssertEqual(tiles.count, 8)
        XCTAssertEqual(bytes, 361 * 120_000)
        XCTAssertLessThan(Double(bytes) / 1_048_576, 45.0)
    }

    func testMatrixCoordinateMapping() {
        let data = makeMatrix(rows: 361, cols: 1000, duration: 100)
        XCTAssertEqual(data.column(forTime: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(data.column(forTime: 100), 1000, accuracy: 1e-9)
        XCTAssertEqual(data.column(forTime: 50), 500, accuracy: 1e-9)
        // Row 0 is the highest frequency (the Python flipud).
        XCTAssertEqual(data.row(forLogFreq: data.logFreqMax), 0, accuracy: 1e-9)
        XCTAssertEqual(data.row(forLogFreq: data.logFreqMin), 361, accuracy: 1e-9)
    }

    func testIntensityMatchesTheWorkersLUT() {
        // spectrogramWorker.ts: lut[i] = floor(pow(i, power) / pow(maxVal, power) * 255)
        for power in [0.5, 1.0, 2.0] {
            let shading = SpectrogramShading(power: power, maxValue: 200, colormap: .viridis)
            for raw in [0.0, 37.0, 128.0, 199.0] {
                let expected = pow(raw, power) / pow(200.0, power)
                XCTAssertEqual(shading.intensity(of: raw), expected, accuracy: 1e-12)
            }
            XCTAssertEqual(shading.intensity(of: 255), 1.0, accuracy: 1e-12)  // clamped above maxVal
        }
    }

    func testColormapNamesRoundTripWithTheWebApp() {
        XCTAssertEqual(Colormap.viridis.webName, "interpolateViridis")
        XCTAssertEqual(Colormap.rdYlBu.webName, "interpolateRdYlBu")
        XCTAssertEqual(Colormap.cubehelixDefault.webName, "interpolateCubehelixDefault")
        for c in Colormap.allCases {
            XCTAssertEqual(Colormap(webName: c.webName), c, "\(c.rawValue)")
        }
        XCTAssertNil(Colormap(webName: "interpolateNope"))
        XCTAssertEqual(Colormap.allCases.count, 38)
    }

    func testColormapTablesAreComplete() {
        for c in Colormap.allCases {
            let table = c.rgbaTable()
            XCTAssertEqual(table.count, 1024, "\(c.rawValue)")
            XCTAssertTrue(table.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 255 })
        }
        // Spot-check Viridis against the well-known matplotlib endpoints (#440154 → #fde725).
        let lo = Colormap.viridis.rgba(at: 0), hi = Colormap.viridis.rgba(at: 1)
        XCTAssertEqual(Int(lo.r), 0x44); XCTAssertEqual(Int(lo.g), 0x01); XCTAssertEqual(Int(lo.b), 0x54)
        XCTAssertEqual(Int(hi.r), 0xfd); XCTAssertEqual(Int(hi.g), 0xe7); XCTAssertEqual(Int(hi.b), 0x25)
    }
}

final class SpectrogramGPUTests: XCTestCase {

    /// CPU reference for one output pixel: viewport -> matrix coords -> bilinear -> intensity
    /// -> colormap. The shader has to agree with this to 1/255.
    private func cpuColor(data: SpectrogramData, viewport: Viewport, shading: SpectrogramShading,
                          px: Int, py: Int, width: Int, height: Int) -> (Int, Int, Int) {
        // Pixel centre in clip space, then in viewport units (y up in Metal's NDC, so the top
        // row of the target is logFreqMax).
        let u = (Double(px) + 0.5) / Double(width)
        let v = (Double(py) + 0.5) / Double(height)
        let t = viewport.timeStart + u * viewport.timeSpan
        let lf = viewport.logFreqMax - v * viewport.logFreqSpan
        let raw = data.bilinear(row: data.row(forLogFreq: lf), column: data.column(forTime: t))
        let c = shading.color(of: raw)
        return (Int(c.r), Int(c.g), Int(c.b))
    }

    private func renderAndRead(data: SpectrogramData, viewport: Viewport, shading: SpectrogramShading,
                               width: Int, height: Int, maxTileColumns: Int? = nil) throws -> [UInt8] {
        guard let renderer = SpectrogramRenderer() else { throw XCTSkip("no Metal device") }
        if let maxTileColumns { renderer.maxTileColumns = maxTileColumns }
        renderer.setData(data)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let target = renderer.device.makeTexture(descriptor: desc) else { throw XCTSkip("no texture") }
        XCTAssertTrue(renderer.render(into: target, viewport: viewport, shading: shading))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            target.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels   // BGRA
    }

    func testGPUMatchesCPUReference() throws {
        let data = makeMatrix(rows: 361, cols: 1024, duration: 120)
        let viewport = Viewport(timeStart: 20, timeEnd: 80,
                                logFreqMin: log2(120), logFreqMax: log2(1200))
        let shading = SpectrogramShading(power: 0.7, maxValue: 255, colormap: .magma)
        let (w, h) = (256, 128)
        let pixels = try renderAndRead(data: data, viewport: viewport, shading: shading,
                                       width: w, height: h)
        for (px, py) in [(37, 19), (128, 64), (211, 103)] {
            let i = (py * w + px) * 4
            let gpu = (Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i + 0]))  // BGRA -> RGB
            let cpu = cpuColor(data: data, viewport: viewport, shading: shading,
                               px: px, py: py, width: w, height: h)
            XCTAssertEqual(gpu.0, cpu.0, accuracy: 1, "R at \(px),\(py)")
            XCTAssertEqual(gpu.1, cpu.1, accuracy: 1, "G at \(px),\(py)")
            XCTAssertEqual(gpu.2, cpu.2, accuracy: 1, "B at \(px),\(py)")
        }
    }

    func testGPUMatchesCPUAcrossATileSeam() throws {
        // Force 64-column tiles so the viewport spans several of them: this is the test that
        // the column offsets in the vertex uv mapping are right.
        let data = makeMatrix(rows: 64, cols: 512, duration: 60)
        let viewport = Viewport(timeStart: 5, timeEnd: 55,
                                logFreqMin: log2(100), logFreqMax: log2(2000))
        let shading = SpectrogramShading(power: 1.0, maxValue: 255, colormap: .viridis)
        let (w, h) = (200, 80)
        let pixels = try renderAndRead(data: data, viewport: viewport, shading: shading,
                                       width: w, height: h, maxTileColumns: 64)
        var checked = 0
        for px in stride(from: 4, to: w, by: 17) {
            for py in stride(from: 4, to: h, by: 23) {
                let t = viewport.timeStart + (Double(px) + 0.5) / Double(w) * viewport.timeSpan
                let col = data.column(forTime: t)
                // Skip columns straddling a tile edge: there the GPU clamps inside each tile
                // (one texel of nearest-neighbour instead of bilinear), a deliberate seam.
                let inTile = col.truncatingRemainder(dividingBy: 64)
                if inTile < 1.0 || inTile > 63.0 { continue }
                let i = (py * w + px) * 4
                let gpu = (Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i + 0]))
                let cpu = cpuColor(data: data, viewport: viewport, shading: shading,
                                   px: px, py: py, width: w, height: h)
                XCTAssertEqual(gpu.0, cpu.0, accuracy: 1, "R at \(px),\(py)")
                XCTAssertEqual(gpu.1, cpu.1, accuracy: 1, "G at \(px),\(py)")
                XCTAssertEqual(gpu.2, cpu.2, accuracy: 1, "B at \(px),\(py)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 10)
    }

    func testVerticesCoverOnlyVisibleTiles() throws {
        guard let renderer = SpectrogramRenderer() else { throw XCTSkip("no Metal device") }
        let data = makeMatrix(rows: 32, cols: 400, duration: 40)
        renderer.maxTileColumns = 100
        renderer.setData(data)
        XCTAssertEqual(renderer.tileCount, 4)
        // Viewport over seconds 12…18 == columns 120…180, entirely inside tile 1.
        let v = Viewport(timeStart: 12, timeEnd: 18, logFreqMin: log2(100), logFreqMax: log2(2000))
        let quads = renderer.vertices(for: v, data: data)
        XCTAssertEqual(quads.map(\.0), [1])
        let uvs = quads[0].1.map(\.uv.x)
        XCTAssertEqual(Double(uvs.min()!), 0.2, accuracy: 1e-5)   // column 120 of tile [100,200)
        XCTAssertEqual(Double(uvs.max()!), 0.8, accuracy: 1e-5)
        // A viewport wider than the whole matrix touches every tile.
        let wide = Viewport(timeStart: -10, timeEnd: 50, logFreqMin: log2(100), logFreqMax: log2(2000))
        XCTAssertEqual(renderer.vertices(for: wide, data: data).map(\.0), [0, 1, 2, 3])
    }
}
