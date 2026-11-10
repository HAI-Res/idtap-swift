import Accelerate
import AVFoundation
import Foundation
import IDTAPCanvas

/// Spectrogram and melograph for a recording on this Mac, made here instead of by the server
/// (`idtap-platform/python/visualization_scripts/make_spec_data.py` and
/// `generate_melograph.py`), in the same shapes the canvas draws for server media.
///
/// - Spectrogram: a variable-Q constant-Q transform as the server's essentia `NSGConstantQ`:
///   75–2400 Hz, 72 bins per octave (361 rows, top row the highest), each bin's bandwidth
///   f/Q + `gammaHz`, one column per 15.1 ms (the server's step), log10 magnitude scaled to
///   0–255 (see `toBytes`). On two recordings it correlates 0.88–0.92 with the server's.
/// - Melograph: YIN pitch (the server uses essentia's Melodia, which is not available here),
///   one value per ~11.6 ms as the server's file, split into lines where the voice stops or
///   jumps by more than 0.2 in natural-log frequency, as the server splits them. On two
///   recordings it has pitch at 70–79% of the server's points, 78–80% of those within 50
///   cents of the server's (most of the rest an octave off), and 11% of its points where the
///   server has none.
public enum LocalAnalysis {
    public static let minHz = 75.0, maxHz = 2400.0, binsPerOctave = 72
    /// Each bin's extra bandwidth (Hz). The server passes `gamma` 20 to essentia, but its
    /// pictures match 4 best: correlation with the server's own spectrogram of the same
    /// recording, two recordings, 3 min each: 0.85/0.80 at 0, 0.92/0.88 at 4, 0.78/0.71 at 20.
    public static let gammaHz = 4.0
    /// Seconds per spectrogram column, as the server's files (measured: 0.015103).
    public static let columnSeconds = 0.015102          // 666 samples at 44.1 kHz, the server's step
    /// Bumped when the analysis changes, so cached results are made again.
    public static let version = 2

    public enum Failure: Error, LocalizedError {
        case unreadable(String), empty
        public var errorDescription: String? {
            switch self {
            case .unreadable(let s): return "The recording could not be read: \(s)"
            case .empty: return "The recording is empty."
            }
        }
    }

    // MARK: Decoding

    /// The whole file as mono Float samples at `sampleRate`: every channel converted to that
    /// rate, then averaged sample by sample (a stereo file's channels are mixed, not dropped).
    public static func monoSamples(of url: URL, sampleRate: Double) throws -> [Float] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        let inFormat = file.processingFormat
        guard file.length > 0 else { throw Failure.empty }
        let channels = max(1, inFormat.channelCount)
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw Failure.unreadable("no converter") }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        let chunk: AVAudioFrameCount = 1 << 16
        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) * sampleRate / inFormat.sampleRate) + 1024)
        var readError: Error?
        var finished = false
        while true {
            let cap = AVAudioFrameCount(Double(chunk) * sampleRate / inFormat.sampleRate) + 1024
            guard let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { break }
            var err: NSError?
            let status = converter.convert(to: buf, error: &err) { _, inStatus in
                if finished { inStatus.pointee = .endOfStream; return nil }
                guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { inStatus.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf, frameCount: chunk) } catch { readError = error; finished = true }
                if inBuf.frameLength == 0 { finished = true; inStatus.pointee = .endOfStream; return nil }
                inStatus.pointee = .haveData
                return inBuf
            }
            if let data = buf.floatChannelData, buf.frameLength > 0 {
                let n = Int(buf.frameLength), c = Int(channels)
                if c == 1 {
                    out.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
                } else {
                    var mix = [Float](repeating: 0, count: n)
                    for ch in 0..<c { vDSP_vadd(mix, 1, data[ch], 1, &mix, 1, vDSP_Length(n)) }
                    var scale = 1 / Float(c)
                    vDSP_vsmul(mix, 1, &scale, &mix, 1, vDSP_Length(n))
                    out.append(contentsOf: mix)
                }
            }
            if status == .error { throw Failure.unreadable(err?.localizedDescription ?? "conversion failed") }
            if status == .endOfStream || (finished && buf.frameLength == 0) { break }
        }
        if let readError, out.isEmpty { throw Failure.unreadable(readError.localizedDescription) }
        guard !out.isEmpty else { throw Failure.empty }
        return out
    }

    // MARK: Spectrogram

    static let cqRate = 22050.0                     // a 333-sample step: the server's 666 at 44.1 kHz
    /// Server spectrograms' median byte is 177–193; ours is scaled so its median lands here.
    static let targetMedianByte: Float = 185

    /// One frequency-domain kernel: the positive-frequency FFT bins that matter, conj(K)/N.
    struct Kernel { var index: [Int32]; var re: [Float]; var im: [Float] }

    static var binCount: Int { Int((Double(binsPerOctave) * log2(maxHz / minHz)).rounded()) + 1 }

    /// The FFT size that holds the longest kernel (the lowest bin's).
    static func fftLog2(sampleRate sr: Double, gamma: Double) -> Int {
        let q = 1 / (pow(2, 1 / Double(binsPerOctave)) - 1)
        let longest = sr / (minHz / q + gamma)
        return max(10, Int(log2(longest).rounded(.up)))
    }

    static func kernels(sampleRate sr: Double, fftLog2: Int, gamma: Double = gammaHz) -> [Kernel] {
        let n = 1 << fftLog2
        let q = 1 / (pow(2, 1 / Double(binsPerOctave)) - 1)
        guard let setup = vDSP_create_fftsetup(vDSP_Length(fftLog2), FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var re = [Float](repeating: 0, count: n), im = [Float](repeating: 0, count: n)
        var out: [Kernel] = []
        for k in 0..<binCount {
            let f = minHz * pow(2, Double(k) / Double(binsPerOctave))
            let bandwidth = f / q + gamma
            let len = min(n, Int((sr / bandwidth).rounded(.up)))
            for i in 0..<n { re[i] = 0; im[i] = 0 }
            let start = (n - len) / 2
            for j in 0..<len {
                let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(j) / Double(len))     // Hann
                let ph = 2 * Double.pi * f * Double(j - len / 2) / sr
                re[start + j] = Float(w * cos(ph) / Double(len))
                im[start + j] = Float(w * sin(ph) / Double(len))
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var z = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    vDSP_fft_zip(setup, &z, 1, vDSP_Length(fftLog2), FFTDirection(FFT_FORWARD))
                }
            }
            var peak: Float = 0
            for j in 1..<(n / 2) { peak = max(peak, re[j] * re[j] + im[j] * im[j]) }
            let keep = peak * 1e-4                                                     // |K| ≥ 1% of its peak
            var kern = Kernel(index: [], re: [], im: [])
            for j in 1..<(n / 2) where re[j] * re[j] + im[j] * im[j] >= keep {
                kern.index.append(Int32(j)); kern.re.append(re[j] / Float(n)); kern.im.append(-im[j] / Float(n))
            }
            out.append(kern)
        }
        return out
    }

    /// The spectrogram of mono samples at `cqRate`, as the canvas draws it.
    public static func spectrogram(samples x: [Float], duration: Double, gamma: Double = gammaHz) -> SpectrogramData {
        let m = magnitudes(samples: x, gamma: gamma)
        return SpectrogramData(rows: m.rows, cols: m.cols, bytes: toBytes(m.values),
                               logFreqMin: log2(minHz), logFreqMax: log2(maxHz), duration: duration)
    }

    /// Constant-Q magnitudes, row-major, row 0 = the top bin (2400 Hz).
    static func magnitudes(samples x: [Float], gamma: Double = gammaHz) -> (rows: Int, cols: Int, values: [Float]) {
        let sr = cqRate, log2n = fftLog2(sampleRate: sr, gamma: gamma), n = 1 << log2n, half = n / 2
        let hop = max(1, Int((columnSeconds * sr).rounded()))
        let cols = max(1, x.count / hop + 1)
        let kerns = kernels(sampleRate: sr, fftLog2: log2n, gamma: gamma)
        let rows = kerns.count
        // the kernels flattened: bin k's entries are start[k]..<start[k + 1]
        var start = [Int](repeating: 0, count: rows + 1)
        for k in 0..<rows { start[k + 1] = start[k] + kerns[k].index.count }
        let idx = kerns.flatMap(\.index), kre = kerns.flatMap(\.re), kim = kerns.flatMap(\.im)
        var mag = [Float](repeating: 0, count: rows * cols)
        let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }
        let blocks = max(1, min(64, cols / 256))
        mag.withUnsafeMutableBufferPointer { magp in
            let magBase = magp.baseAddress!
            x.withUnsafeBufferPointer { xp in
            idx.withUnsafeBufferPointer { ip in
            kre.withUnsafeBufferPointer { krp in
            kim.withUnsafeBufferPointer { kip in
            start.withUnsafeBufferPointer { sp in
                DispatchQueue.concurrentPerform(iterations: blocks) { b in
                    let c0 = cols * b / blocks, c1 = cols * (b + 1) / blocks
                    let frame = UnsafeMutablePointer<Float>.allocate(capacity: n)
                    let re = UnsafeMutablePointer<Float>.allocate(capacity: half)
                    let im = UnsafeMutablePointer<Float>.allocate(capacity: half)
                    defer { frame.deallocate(); re.deallocate(); im.deallocate() }
                    var z = DSPSplitComplex(realp: re, imagp: im)
                    for c in c0..<c1 {
                        let s0 = c * hop - half
                        let lo = max(0, -s0), hi = min(n, xp.count - s0)
                        frame.initialize(repeating: 0, count: n)
                        if hi > lo { (frame + lo).update(from: xp.baseAddress! + s0 + lo, count: hi - lo) }
                        frame.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &z, 1, vDSP_Length(half)) }
                        vDSP_fft_zrip(setup, &z, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                        for k in 0..<rows {
                            var accR = Float(0), accI = Float(0)
                            for m in sp[k]..<sp[k + 1] {
                                let j = Int(ip[m]), xr = re[j], xi = im[j], kr = krp[m], ki = kip[m]
                                accR += xr * kr - xi * ki
                                accI += xr * ki + xi * kr
                            }
                            magBase[(rows - 1 - k) * cols + c] = (accR * accR + accI * accI).squareRoot()
                        }
                    }
                }
            }}}}}
        }
        return (rows, cols, mag)
    }

    /// log10 magnitude scaled to 0–255, the loudest at the top as `make_spec_data.py` does.
    /// The server stretches the scale down to the quietest value; that makes a recording with
    /// digital silence in it washed out, so here the bottom is set instead so the median byte
    /// lands where server spectrograms' do (`targetMedianByte`), and quieter values clamp to 0.
    static func toBytes(_ mag: [Float]) -> Data {
        var minNonZero = Float.greatestFiniteMagnitude
        for v in mag where v > 0 && v < minNonZero { minNonZero = v }
        if minNonZero == .greatestFiniteMagnitude { return Data(count: mag.count) }
        var hi = -Float.greatestFiniteMagnitude
        var logs = [Float](repeating: 0, count: mag.count)
        for i in mag.indices {
            let l = log10(max(mag[i], minNonZero))
            logs[i] = l; hi = max(hi, l)
        }
        var sample = stride(from: 0, to: logs.count, by: max(1, logs.count / 200_000)).map { logs[$0] }
        sample.sort()
        let median = sample.isEmpty ? hi : sample[sample.count / 2]
        let lo = hi - (hi - median) * 256 / (256 - targetMedianByte)
        let scale = hi > lo ? 256 / (hi - lo) : 0
        var out = Data(count: mag.count)
        out.withUnsafeMutableBytes { p in
            let b = p.bindMemory(to: UInt8.self)
            for i in logs.indices { b[i] = UInt8(min(255, max(0, Int((logs[i] - lo) * scale)))) }
        }
        return out
    }

    // MARK: Melograph

    static let pitchRate = 22050.0
    static let pitchHop = 256                     // 11.6 ms, the server file's time_increment
    static let pitchWindow = 512
    public static let yinThreshold: Float = 0.2   // server comparison: 0.15 finds less, 0.25 is wronger
    static let silenceDB: Float = 45              // frames this far below the loudest are unvoiced

    /// Pitch per frame (Hz, 0 = unvoiced) of mono samples at `pitchRate`, by YIN.
    public static func pitch(samples x: [Float], threshold: Float = yinThreshold, foldOctaves: Bool = true) -> (hz: [Float], frameSeconds: Double) {
        let sr = pitchRate, w = pitchWindow
        let tauMin = Int(sr / maxHz), tauMax = Int((sr / minHz).rounded(.up))
        // Too short for one full window plus the longest lag: no frames (integer division
        // truncates toward zero, so the subtraction alone would give one frame here).
        guard x.count >= w + tauMax else { return ([], Double(pitchHop) / sr) }
        let frames = (x.count - w - tauMax) / pitchHop + 1
        guard frames > 0 else { return ([], Double(pitchHop) / sr) }
        // prefix sums of squares, for each window's energy
        var cum = [Double](repeating: 0, count: x.count + 1)
        for i in 0..<x.count { cum[i + 1] = cum[i] + Double(x[i]) * Double(x[i]) }
        var rms = [Float](repeating: 0, count: frames)
        for f in 0..<frames { let s = f * pitchHop; rms[f] = Float(((cum[s + w] - cum[s]) / Double(w)).squareRoot()) }
        let gate = (rms.max() ?? 0) * pow(10, -silenceDB / 20)
        var hz = [Float](repeating: 0, count: frames)
        let blocks = max(1, min(64, frames / 512))
        hz.withUnsafeMutableBufferPointer { hp in
            let hzBase = hp.baseAddress!
            x.withUnsafeBufferPointer { xp in
                DispatchQueue.concurrentPerform(iterations: blocks) { b in
                    var corr = [Float](repeating: 0, count: tauMax + 1)
                    var d = [Float](repeating: 0, count: tauMax + 1)
                    for f in (frames * b / blocks)..<(frames * (b + 1) / blocks) where rms[f] > gate && rms[f] > 0 {
                        let s = f * pitchHop
                        // corr[τ] = Σ_p x[s+τ+p]·x[s+p]
                        vDSP_conv(xp.baseAddress! + s, 1, xp.baseAddress! + s, 1, &corr, 1, vDSP_Length(tauMax + 1), vDSP_Length(w))
                        let e0 = cum[s + w] - cum[s]
                        d[0] = 0
                        var running: Float = 0
                        var best = -1
                        for tau in 1...tauMax {
                            let et = cum[s + tau + w] - cum[s + tau]
                            let diff = Float(e0 + et) - 2 * corr[tau]
                            running += diff
                            d[tau] = running > 0 ? diff * Float(tau) / running : 1
                        }
                        var tau = tauMin
                        while tau <= tauMax {
                            if d[tau] < threshold {
                                while tau + 1 <= tauMax && d[tau + 1] < d[tau] { tau += 1 }
                                best = tau
                                break
                            }
                            tau += 1
                        }
                        guard best > 0 else { continue }
                        var t = Float(best)
                        if best > 1 && best < tauMax {                                       // parabolic refinement
                            let a = d[best - 1], c = d[best], e = d[best + 1]
                            let den = a - 2 * c + e
                            if den != 0 { t += 0.5 * (a - e) / den }
                        }
                        let f0 = Float(sr) / t
                        if f0 >= Float(minHz) && f0 <= Float(maxHz) { hzBase[f] = f0 }
                    }
                }
            }
        }
        if foldOctaves { fold(&hz) }
        return (hz, Double(pitchHop) / sr)
    }

    /// Octave slips: a frame about an octave away from the median of the voiced frames around
    /// it (±15 frames, ~0.35 s) is moved into that octave.
    static func fold(_ hz: inout [Float], radius: Int = 15) {
        let src = hz
        var window: [Float] = []
        window.reserveCapacity(2 * radius + 1)
        for i in src.indices where src[i] > 0 {
            window.removeAll(keepingCapacity: true)
            for j in max(0, i - radius)...min(src.count - 1, i + radius) where src[j] > 0 { window.append(src[j]) }
            guard window.count >= 5 else { continue }
            window.sort()
            let med = window[window.count / 2]
            let oct = log2(src[i] / med)
            if abs(oct - 1) < 0.2 { hz[i] = src[i] / 2 } else if abs(oct + 1) < 0.2 { hz[i] = src[i] * 2 }
        }
    }

    /// Lines of the melograph from per-frame pitch: a line runs while the voice sounds and no
    /// step between neighbouring frames exceeds 0.2 in natural-log frequency (the server's
    /// rule). Lines shorter than `minPoints` are dropped.
    public static func melograph(hz: [Float], frameSeconds: Double, minPoints: Int = 3) -> MelographData {
        let centre = Double(pitchWindow) / pitchRate / 2                   // time of a frame's middle
        var chunks: [[SIMDPoint]] = []
        var cur: [SIMDPoint] = []
        var prev: Float = 0
        func flush() { if cur.count >= minPoints { chunks.append(cur) }; cur = [] }
        for (i, f) in hz.enumerated() {
            if f <= 0 { flush(); prev = 0; continue }
            if prev > 0 && abs(log(f / prev)) > 0.2 { flush() }
            cur.append(SIMDPoint(t: Double(i) * frameSeconds + centre, lf: log2(Double(f))))
            prev = f
        }
        flush()
        return MelographData(chunks: chunks)
    }

    // MARK: Both

    /// Spectrogram and melograph of an audio file. Seconds for a 10-minute recording: a few.
    public static func analyse(url: URL) throws -> (spectrogram: SpectrogramData, melograph: MelographData, duration: Double) {
        let x = try monoSamples(of: url, sampleRate: cqRate)               // (cqRate == pitchRate)
        let duration = Double(x.count) / cqRate
        let spec = spectrogram(samples: x, duration: duration)
        let p = pitch(samples: x)
        return (spec, melograph(hz: p.hz, frameSeconds: p.frameSeconds), duration)
    }
}
