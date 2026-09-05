// SpectrogramRenderer — the constant-Q matrix on the GPU.
//
// The matrix is uploaded once as R8Unorm tiles (columns split at 16,384). Every frame draws
// one textured quad per visible tile, mapping the viewport (time × log2 Hz) into texture
// coordinates; the fragment shader applies the intensity exponent and the colormap LUT. No
// CPU work per frame beyond four vertices per tile, so pan and zoom are a redraw, not a
// re-scale — the web app's scale/intensify/colorize worker pipeline disappears entirely.
//
// Nothing here animates: the renderer draws when asked and never owns a display link.

import Foundation
import Metal
import QuartzCore
import simd

public final class SpectrogramRenderer {

    public struct Vertex {
        var position: SIMD2<Float>
        var uv: SIMD2<Float>
    }

    private struct ShadingUniforms {
        var invMax: Float
        var power: Float
    }

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private var pipelineFormat: MTLPixelFormat = .invalid

    private var tileTextures: [MTLTexture] = []
    private var tiles: [SpectrogramTile] = []
    private var colormapTexture: MTLTexture?
    private var colormapInTexture: Colormap?

    public private(set) var data: SpectrogramData?

    /// Column width of one tile. Only the tests lower it (to exercise seams on a small matrix).
    public var maxTileColumns: Int = SpectrogramTiling.maxTileColumns

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
    }

    // MARK: - Data

    /// Uploads the matrix as tiles. Cheap to call again with the same data only if you want the
    /// upload repeated; the caller decides when the piece changed.
    public func setData(_ data: SpectrogramData?) {
        self.data = data
        tileTextures.removeAll()
        tiles.removeAll()
        guard let data, data.rows > 0, data.cols > 0,
              data.bytes.count >= data.rows * data.cols else { return }
        tiles = SpectrogramTiling.tiles(cols: data.cols, rows: data.rows, maxColumns: maxTileColumns)
        for tile in tiles {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r8Unorm, width: tile.columnCount, height: tile.rows, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let tex = device.makeTexture(descriptor: desc) else { continue }
            let bytes = SpectrogramTiling.tileBytes(data, tile: tile)
            bytes.withUnsafeBytes { raw in
                tex.replace(region: MTLRegionMake2D(0, 0, tile.columnCount, tile.rows),
                            mipmapLevel: 0,
                            withBytes: raw.baseAddress!,
                            bytesPerRow: tile.columnCount)
            }
            tileTextures.append(tex)
        }
    }

    public var tileCount: Int { tiles.count }
    public var tileDescriptors: [SpectrogramTile] { tiles }

    // MARK: - Drawing

    /// Draws the visible part of the matrix into `texture`. `clear` false composites over what
    /// is already there (the timeline always clears, the tests sometimes do not).
    @discardableResult
    public func render(into texture: MTLTexture,
                       viewport: Viewport,
                       shading: SpectrogramShading,
                       clearColor: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1),
                       waitForCompletion: Bool = true) -> Bool {
        guard let data, !tiles.isEmpty else { return false }
        guard let pipeline = pipeline(for: texture.pixelFormat) else { return false }
        let quads = vertices(for: viewport, data: data)
        guard !quads.isEmpty else { return false }
        guard let lut = colormapTexture(for: shading.colormap),
              let buffer = queue.makeCommandBuffer() else { return false }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clearColor
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        var uniforms = ShadingUniforms(invMax: Float(1.0 / max(shading.maxValue, 1)),
                                       power: Float(shading.power))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShadingUniforms>.stride, index: 0)
        encoder.setFragmentTexture(lut, index: 1)
        for (index, verts) in quads {
            var v = verts
            encoder.setVertexBytes(&v, length: MemoryLayout<Vertex>.stride * v.count, index: 0)
            encoder.setFragmentTexture(tileTextures[index], index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        buffer.commit()
        if waitForCompletion { buffer.waitUntilCompleted() }
        return true
    }

    /// Draws into a CAMetalLayer's next drawable and presents it. Called from the view's
    /// synchronous redraw — there is no display link anywhere in this package.
    @discardableResult
    public func render(to layer: CAMetalLayer, viewport: Viewport, shading: SpectrogramShading) -> Bool {
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return false }
        if layer.device == nil { layer.device = device }
        guard let drawable = layer.nextDrawable() else { return false }
        let ok = render(into: drawable.texture, viewport: viewport, shading: shading,
                        clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                        waitForCompletion: true)
        guard ok else { return false }
        // presentsWithTransaction is set on the layer, so present on this thread after the work
        // is done: the spectrogram and the CoreGraphics layers land in the same frame.
        drawable.present()
        return true
    }

    /// One quad per visible tile: clip-space positions and matrix texture coordinates.
    /// Internal so the tests can check the mapping without a GPU.
    func vertices(for viewport: Viewport, data: SpectrogramData) -> [(Int, [Vertex])] {
        guard viewport.timeSpan > 0, viewport.logFreqSpan > 0, data.duration > 0 else { return [] }
        // Vertical extent: the matrix only covers its own pitch range.
        let lfLow = max(viewport.logFreqMin, data.logFreqMin)
        let lfHigh = min(viewport.logFreqMax, data.logFreqMax)
        guard lfHigh > lfLow else { return [] }
        let yLow = Float((lfLow - viewport.logFreqMin) / viewport.logFreqSpan * 2 - 1)
        let yHigh = Float((lfHigh - viewport.logFreqMin) / viewport.logFreqSpan * 2 - 1)
        let vTop = Float(data.row(forLogFreq: lfHigh) / Double(data.rows))
        let vBottom = Float(data.row(forLogFreq: lfLow) / Double(data.rows))

        var out: [(Int, [Vertex])] = []
        for (i, tile) in tiles.enumerated() where i < tileTextures.count || tileTextures.isEmpty {
            let tileStart = Double(tile.columnOffset) / Double(data.cols) * data.duration
            let tileEnd = Double(tile.columnEnd) / Double(data.cols) * data.duration
            let t0 = max(viewport.timeStart, tileStart)
            let t1 = min(viewport.timeEnd, tileEnd)
            guard t1 > t0 else { continue }
            let x0 = Float((t0 - viewport.timeStart) / viewport.timeSpan * 2 - 1)
            let x1 = Float((t1 - viewport.timeStart) / viewport.timeSpan * 2 - 1)
            let u0 = Float((data.column(forTime: t0) - Double(tile.columnOffset)) / Double(tile.columnCount))
            let u1 = Float((data.column(forTime: t1) - Double(tile.columnOffset)) / Double(tile.columnCount))
            // Triangle strip: TL, BL, TR, BR in clip space (y up), v = 0 at the top row.
            out.append((i, [
                Vertex(position: SIMD2(x0, yHigh), uv: SIMD2(u0, vTop)),
                Vertex(position: SIMD2(x0, yLow), uv: SIMD2(u0, vBottom)),
                Vertex(position: SIMD2(x1, yHigh), uv: SIMD2(u1, vTop)),
                Vertex(position: SIMD2(x1, yLow), uv: SIMD2(u1, vBottom)),
            ]))
        }
        return out
    }

    // MARK: - Resources

    private func pipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let pipeline, pipelineFormat == format { return pipeline }
        guard let library = try? device.makeLibrary(source: spectrogramShaderSource, options: nil),
              let vfn = library.makeFunction(name: "spectrogram_vertex"),
              let ffn = library.makeFunction(name: "spectrogram_fragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = format
        guard let state = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        pipeline = state
        pipelineFormat = format
        return state
    }

    private func colormapTexture(for map: Colormap) -> MTLTexture? {
        if let colormapTexture, colormapInTexture == map { return colormapTexture }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 256, height: 1, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        let table = map.rgbaTable()
        table.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: 256 * 4)
        }
        colormapTexture = tex
        colormapInTexture = map
        return tex
    }
}
