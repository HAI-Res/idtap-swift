import CryptoKit
import Foundation
import IDTAPAnalysis
import IDTAPCanvas

/// Spectrogram and melograph for a recording kept on this Mac (swara.studio makes them only
/// for its own recordings). Made here by `LocalAnalysis` in the background and cached in
/// `~/Library/Caches/studio.swara.idtap/Local Media/`, keyed by the file's path, size and date
/// and the analysis version, so a recording is analysed once.
enum LocalMedia {
    struct Result: Sendable {
        var spectrogram: SpectrogramData
        var melograph: MelographData
    }

    static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("studio.swara.idtap/Local Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func key(for recording: URL) -> String? {
        guard let v = try? recording.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let date = v.contentModificationDate else { return nil }
        let s = "\(recording.standardizedFileURL.path)|\(size)|\(date.timeIntervalSince1970)|v\(LocalAnalysis.version)"
        return SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The cached result for this recording, if it was analysed before (and has not changed).
    static func cached(for recording: URL) -> Result? {
        guard let key = key(for: recording),
              let spec = try? Data(contentsOf: cacheFolder.appendingPathComponent(key + ".spec"), options: .mappedIfSafe),
              let melo = try? Data(contentsOf: cacheFolder.appendingPathComponent(key + ".melo")) else { return nil }
        guard let s = decodeSpectrogram(spec), let m = decodeMelograph(melo) else { return nil }
        return Result(spectrogram: s, melograph: m)
    }

    /// Analyse the recording off the main thread (a few seconds for ten minutes in Release)
    /// and cache the result.
    static func analyse(_ recording: URL) async throws -> Result {
        try await Task.detached(priority: .userInitiated) {
            let r = try LocalAnalysis.analyse(url: recording)
            let result = Result(spectrogram: r.spectrogram, melograph: r.melograph)
            if let key = key(for: recording) {
                try? encodeSpectrogram(result.spectrogram).write(to: cacheFolder.appendingPathComponent(key + ".spec"), options: .atomic)
                try? encodeMelograph(result.melograph).write(to: cacheFolder.appendingPathComponent(key + ".melo"), options: .atomic)
            }
            return result
        }.value
    }

    // MARK: Files: a small header, then the data (little-endian)

    private static let specMagic: UInt32 = 0x49445331   // "IDS1"
    private static let meloMagic: UInt32 = 0x49444D31   // "IDM1"

    static func encodeSpectrogram(_ s: SpectrogramData) -> Data {
        var d = Data()
        append(&d, specMagic); append(&d, UInt32(s.rows)); append(&d, UInt32(s.cols))
        append(&d, s.logFreqMin); append(&d, s.logFreqMax); append(&d, s.duration)
        d.append(s.bytes)
        return d
    }

    static func decodeSpectrogram(_ d: Data) -> SpectrogramData? {
        var o = 0
        guard let magic: UInt32 = read(d, &o), magic == specMagic, let rows: UInt32 = read(d, &o), let cols: UInt32 = read(d, &o),
              let lo: Double = read(d, &o), let hi: Double = read(d, &o), let dur: Double = read(d, &o),
              d.count - o == Int(rows) * Int(cols) else { return nil }
        return SpectrogramData(rows: Int(rows), cols: Int(cols), bytes: d.subdata(in: o..<d.count),
                               logFreqMin: lo, logFreqMax: hi, duration: dur)
    }

    static func encodeMelograph(_ m: MelographData) -> Data {
        var d = Data()
        append(&d, meloMagic); append(&d, UInt32(m.chunks.count))
        for c in m.chunks {
            append(&d, UInt32(c.count))
            for p in c { append(&d, p.t); append(&d, p.lf) }
        }
        return d
    }

    static func decodeMelograph(_ d: Data) -> MelographData? {
        var o = 0
        guard let magic: UInt32 = read(d, &o), magic == meloMagic, let n: UInt32 = read(d, &o) else { return nil }
        var chunks: [[SIMDPoint]] = []
        chunks.reserveCapacity(Int(n))
        for _ in 0..<n {
            guard let count: UInt32 = read(d, &o) else { return nil }
            var pts: [SIMDPoint] = []
            pts.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let t: Double = read(d, &o), let lf: Double = read(d, &o) else { return nil }
                pts.append(SIMDPoint(t: t, lf: lf))
            }
            chunks.append(pts)
        }
        return o == d.count ? MelographData(chunks: chunks) : nil
    }

    private static func append<T: FixedWidthInteger>(_ d: inout Data, _ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    private static func append(_ d: inout Data, _ v: Double) { append(&d, v.bitPattern) }
    private static func read<T: FixedWidthInteger>(_ d: Data, _ o: inout Int) -> T? {
        let n = MemoryLayout<T>.size
        guard o + n <= d.count else { return nil }
        var v: T = 0
        withUnsafeMutableBytes(of: &v) { d.copyBytes(to: $0, from: (d.startIndex + o)..<(d.startIndex + o + n)) }
        o += n
        return T(littleEndian: v)
    }
    private static func read(_ d: Data, _ o: inout Int) -> Double? {
        guard let bits: UInt64 = read(d, &o) else { return nil }
        return Double(bitPattern: bits)
    }
}
