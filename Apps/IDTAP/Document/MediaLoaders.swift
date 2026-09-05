import AVFoundation
import Foundation
import Compression
import IDTAPAPI
import IDTAPCanvas

/// Turns the server's media files into canvas data. Spectrogram: `spec_shape.json`
/// `{"shape":[rows, cols]}` + `spec_data.gz` (gzip of a row-major uint8 matrix, top row =
/// highest frequency, 75–2400 Hz). Melograph: `{data_chunks, time_chunk_starts, time_increment}`.
enum MediaLoaders {
    static func spectrogram(from media: MediaBundle, duration: Double) async throws -> SpectrogramData {
        guard let shapeURL = media.specShapeURL, let dataURL = media.specDataURL else {
            throw MediaError.missing("spectrogram")
        }
        let shapeJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: shapeURL)) as? [String: Any]
        guard let shape = shapeJSON?["shape"] as? [Int], shape.count == 2 else {
            throw MediaError.malformed("spec_shape.json")
        }
        let rows = shape[0], cols = shape[1]
        let raw: Data
        let u8URL = media.specBytesURL ?? dataURL.deletingPathExtension().appendingPathExtension("u8")
        if FileManager.default.fileExists(atPath: u8URL.path) {
            raw = try Data(contentsOf: u8URL, options: .mappedIfSafe)
        } else {
            raw = try gunzip(Data(contentsOf: dataURL), expectedSize: rows * cols)
            try? raw.write(to: u8URL)
        }
        guard raw.count == rows * cols else {
            throw MediaError.malformed("spec_data.gz size \(raw.count) ≠ \(rows)×\(cols)")
        }
        return SpectrogramData(rows: rows, cols: cols, bytes: raw,
                               logFreqMin: log2(75), logFreqMax: log2(2400), duration: duration)
    }

    /// Length of the recording file in seconds (header read only).
    static func recordingDuration(of url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url), f.fileFormat.sampleRate > 0 else { return nil }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// Keep only the columns covering [start, end] seconds of a `total`-second recording and
    /// re-time the matrix to the excerpt, as the web worker's `initialize(start, end)` does.
    static func crop(_ s: SpectrogramData, start: Double, end: Double, total: Double) -> SpectrogramData {
        guard total > 0, end > start else { return s }
        let c0 = max(0, Int(floor(Double(s.cols) * start / total)))
        let c1 = min(s.cols, Int(ceil(Double(s.cols) * end / total)))
        guard c1 > c0 else { return s }
        let w = c1 - c0
        var out = Data(count: s.rows * w)
        s.bytes.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                for r in 0..<s.rows {
                    memcpy(dst.baseAddress! + r * w, src.baseAddress! + r * s.cols + c0, w)
                }
            }
        }
        return SpectrogramData(rows: s.rows, cols: w, bytes: out, logFreqMin: s.logFreqMin,
                               logFreqMax: s.logFreqMax, duration: end - start)
    }

    /// Shift melograph times by `-start` and drop chunks outside the excerpt.
    static func crop(_ m: MelographData, start: Double, end: Double) -> MelographData {
        var chunks: [[SIMDPoint]] = []
        for chunk in m.chunks {
            let pts = chunk.filter { $0.t >= start && $0.t <= end }.map { SIMDPoint(t: $0.t - start, lf: $0.lf) }
            if pts.count > 1 { chunks.append(pts) }
        }
        return MelographData(chunks: chunks)
    }

    static func melograph(from media: MediaBundle) async throws -> MelographData {
        guard let url = media.melographURL else { throw MediaError.missing("melograph") }
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        guard let chunks = obj?["data_chunks"] as? [[Double]],
              let starts = obj?["time_chunk_starts"] as? [Double],
              let inc = obj?["time_increment"] as? Double else {
            throw MediaError.malformed("melograph.json")
        }
        var out: [[SIMDPoint]] = []
        out.reserveCapacity(chunks.count)
        for (i, chunk) in chunks.enumerated() where i < starts.count {
            var pts: [SIMDPoint] = []
            pts.reserveCapacity(chunk.count)
            for (j, hz) in chunk.enumerated() where hz > 0 {
                pts.append(SIMDPoint(t: starts[i] + Double(j) * inc, lf: log2(hz)))
            }
            if pts.count > 1 { out.append(pts) }
        }
        return MelographData(chunks: out)
    }

    /// Minimal gzip reader: skips the header (RFC 1952) and inflates the raw deflate stream
    /// with the Compression framework.
    static func gunzip(_ data: Data, expectedSize: Int) throws -> Data {
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b, data[2] == 8 else {
            throw MediaError.malformed("not gzip")
        }
        let flags = data[3]
        var pos = 10
        if flags & 0x04 != 0 { // FEXTRA
            let xlen = Int(data[pos]) | Int(data[pos + 1]) << 8
            pos += 2 + xlen
        }
        if flags & 0x08 != 0 { while pos < data.count, data[pos] != 0 { pos += 1 }; pos += 1 } // FNAME
        if flags & 0x10 != 0 { while pos < data.count, data[pos] != 0 { pos += 1 }; pos += 1 } // FCOMMENT
        if flags & 0x02 != 0 { pos += 2 } // FHCRC
        let payload = data.subdata(in: pos..<(data.count - 8))
        let capacity = max(expectedSize, 1)
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { dst.deallocate() }
        let n = payload.withUnsafeBytes { src -> Int in
            compression_decode_buffer(dst, capacity,
                                      src.bindMemory(to: UInt8.self).baseAddress!, payload.count,
                                      nil, COMPRESSION_ZLIB)
        }
        guard n > 0 else { throw MediaError.malformed("inflate failed") }
        return Data(bytes: dst, count: n)
    }
}

enum MediaError: LocalizedError {
    case missing(String)
    case malformed(String)
    var errorDescription: String? {
        switch self {
        case .missing(let s): return "Missing media: \(s)"
        case .malformed(let s): return "Malformed media: \(s)"
        }
    }
}
