// Tiling and sampling of the constant-Q matrix.
//
// The server ships a `rows × cols` uint8 matrix (rows = 361 = 72 bins/octave × 5 octaves + 1,
// spanning log2(75)…log2(2400), TOP row = highest frequency because the Python flips it).
// A 30-minute recording is ~120,000 columns; Metal textures cap at 16,384 per dimension on
// Apple silicon, so the matrix is uploaded as a strip of R8Unorm tiles cut on column
// boundaries. 361 × 120,000 as eight tiles is ~43 MB — one copy, no mipmaps.
//
// This file is pure arithmetic so the tests can check it without a GPU, and so the CPU
// reference for the shader lives next to the tiling it has to agree with.

import Foundation

public struct SpectrogramTile: Equatable, Sendable {
    /// Column of the full matrix that this tile's column 0 holds.
    public var columnOffset: Int
    public var columnCount: Int
    public var rows: Int
    public var columnEnd: Int { columnOffset + columnCount }
}

public enum SpectrogramTiling {
    /// Apple silicon's maximum 2D texture dimension. The brief's 16,384.
    public static let maxTileColumns = 16_384

    public static func tiles(cols: Int, rows: Int, maxColumns: Int = maxTileColumns) -> [SpectrogramTile] {
        guard cols > 0, rows > 0, maxColumns > 0 else { return [] }
        var out: [SpectrogramTile] = []
        var offset = 0
        while offset < cols {
            let n = min(maxColumns, cols - offset)
            out.append(SpectrogramTile(columnOffset: offset, columnCount: n, rows: rows))
            offset += n
        }
        return out
    }

    /// Bytes of one tile, laid out row-major `rows × columnCount`, ready for
    /// `replace(region:mipmapLevel:withBytes:bytesPerRow:)`.
    public static func tileBytes(_ data: SpectrogramData, tile: SpectrogramTile) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: tile.rows * tile.columnCount)
        data.bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return }
            out.withUnsafeMutableBufferPointer { dst in
                for r in 0..<tile.rows {
                    let srcRow = base + r * data.cols + tile.columnOffset
                    let dstRow = dst.baseAddress! + r * tile.columnCount
                    dstRow.update(from: srcRow, count: tile.columnCount)
                }
            }
        }
        return out
    }
}

public extension SpectrogramData {
    /// Fractional column for a musical time (column centres sit at (i + 0.5) / cols of the
    /// duration, matching the way the worker scales the matrix across the recording).
    func column(forTime t: Double) -> Double {
        guard duration > 0 else { return 0 }
        return t / duration * Double(cols)
    }

    /// Fractional row for a log2 frequency. Row 0 is the HIGHEST frequency (`logFreqMax`).
    func row(forLogFreq lf: Double) -> Double {
        let span = logFreqMax - logFreqMin
        guard span > 0 else { return 0 }
        return (logFreqMax - lf) / span * Double(rows)
    }

    func value(row r: Int, column c: Int) -> UInt8 {
        guard r >= 0, r < rows, c >= 0, c < cols else { return 0 }
        return bytes[bytes.startIndex + r * cols + c]
    }

    /// Bilinear sample in matrix coordinates (fractional row/column, texel centres at +0.5),
    /// the same filtering the Metal sampler does with `.linear`.
    func bilinear(row fr: Double, column fc: Double) -> Double {
        let y = min(max(fr - 0.5, 0), Double(rows - 1))
        let x = min(max(fc - 0.5, 0), Double(cols - 1))
        let r0 = Int(y.rounded(.down)), c0 = Int(x.rounded(.down))
        let r1 = min(r0 + 1, rows - 1), c1 = min(c0 + 1, cols - 1)
        let fy = y - Double(r0), fx = x - Double(c0)
        let v00 = Double(value(row: r0, column: c0)), v01 = Double(value(row: r0, column: c1))
        let v10 = Double(value(row: r1, column: c0)), v11 = Double(value(row: r1, column: c1))
        let top = v00 * (1 - fx) + v01 * fx
        let bottom = v10 * (1 - fx) + v11 * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Largest byte in the matrix; the worker's `maxVal`, the denominator of the intensity LUT.
    /// A scan of the whole matrix (tens of MB for a long recording): callers compute it once per
    /// matrix, never per redraw. Scans raw memory, not `Data`'s generic iterator, which is very
    /// slow unoptimised.
    func maxValue() -> UInt8 {
        guard !bytes.isEmpty else { return 255 }
        return bytes.withUnsafeBytes { raw -> UInt8 in
            let p = raw.bindMemory(to: UInt8.self)
            var m: UInt8 = 0
            for v in p where v > m {
                m = v
                if m == 255 { break }
            }
            return m
        }
    }
}

/// How a raw matrix byte becomes a colour, mirroring spectrogramWorker.ts:
/// `lut[i] = floor(pow(i, power) / pow(maxVal, power) * 255)`, then the d3 colormap.
public struct SpectrogramShading: Equatable, Sendable {
    /// The worker's `power` (1 = linear). < 1 lifts quiet detail, > 1 crushes it.
    public var power: Double
    /// The worker's `maxVal`: the largest byte of the (cropped) matrix.
    public var maxValue: Double
    public var colormap: Colormap

    public init(power: Double = 1, maxValue: Double = 255, colormap: Colormap = .viridis) {
        self.power = power; self.maxValue = maxValue; self.colormap = colormap
    }

    /// Normalised intensity in 0…1 for a raw matrix value.
    public func intensity(of raw: Double) -> Double {
        guard maxValue > 0 else { return 0 }
        return min(max(pow(min(max(raw / maxValue, 0), 1), power), 0), 1)
    }

    public func color(of raw: Double) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        colormap.rgba(at: intensity(of: raw))
    }
}
