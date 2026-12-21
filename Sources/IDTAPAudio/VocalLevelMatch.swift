import AVFoundation
import IDTAPDSP
import IDTAPScore
import IdtapKlatt

/// Static, per-document balance. The user faders multiply these gains afterwards.
/// Measured off the audio thread using a separate file reader and a private Klatt singer.
public struct VocalLevelMatch: Sendable, Equatable {
    public let voiceGain: Float
    public let recordingGain: Float
    public let differenceDB: Double
    public let windows: Int

    // Limit boost on either input. Share the remaining difference with the other
    // input and reserve peak headroom for playing the two streams together.
    static func balance(_ offsets: [Double], voicePeak: Double, recordingPeak: Double) -> Self? {
        let values = offsets.filter(\.isFinite).sorted()
        guard values.count >= 4, voicePeak.isFinite, recordingPeak.isFinite else { return nil }
        let n = values.count
        guard values[3 * n / 4] - values[n / 4] <= 12 else { return nil }
        let median = (values[(n-1)/2] + values[n/2]) / 2
        let db = min(24, max(-18, median))
        let ratio = pow(10, db / 20)
        let rec = min(1, 2 / ratio, 0.9 / max(0.01, max(1, recordingPeak) + ratio * max(0.25, voicePeak)))
        return Self(voiceGain: Float(rec * ratio), recordingGain: Float(rec), differenceDB: db, windows: n)
    }

    // For a mix, estimate voiced energy from autocovariance one pitch period apart.
    // An unrelated instrument or a transient contributes much less than to full-mix RMS.
    // Using the same weighting on both signals removes much of the bass/drone bias.
    static func energy(_ samples: [Double], rate: Double, pitches: ArraySlice<Double>,
                       periodic: Bool) -> Double? {
        guard !samples.isEmpty, rate > 0, rate.isFinite else { return nil }
        var x = samples
        let pole = exp(-2 * Double.pi * 140 / rate)
        var low = x[0]
        for i in x.indices {
            low += (1 - pole) * (x[i] - low)
            x[i] -= low
        }
        var total = 0.0, voiced = 0.0, count = 0
        for (frame, hz) in pitches.enumerated() where hz >= 65 && hz <= 1300 {
            let lag = rate / hz
            let k = Int(lag), f = lag - Double(k)
            let start = max(k + 1, Int(Double(frame) * rate / VocalPart.frameRate))
            let end = min(x.count, Int(Double(frame + 1) * rate / VocalPart.frameRate))
            guard start < end else { continue }
            var power = 0.0, correlation = 0.0
            for j in start..<end {
                power += x[j] * x[j]
                if periodic { correlation += x[j] * ((1-f) * x[j-k] + f * x[j-k-1]) }
            }
            total += power
            voiced += periodic ? max(0, correlation) : power
            count += end - start
        }
        guard count > 0, total > 0, voiced >= 0.20 * total else { return nil }
        let mean = voiced / Double(count)
        return mean.isFinite && mean > 1e-8 ? mean : nil
    }

    /// Sample up to 48 voiced 400 ms windows spread across the performance.
    /// Long rests, unreliable pitch, silence, and very short scores cannot set the mix.
    public static func measure(part: VocalPart, voice: VocalVoice?, recording: URL,
                               offset: Double = 0, length: Double? = nil) -> Self? {
        guard offset.isFinite, offset >= 0, !Task.isCancelled,
              let file = try? AVAudioFile(forReading: recording, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return nil }
        let rate = file.processingFormat.sampleRate
        let available = min(length ?? .infinity, Double(file.length) / rate - offset)
        guard available.isFinite, available >= 0.4, rate >= 8000, rate <= 384000 else { return nil }
        let frames = min(part.f0.count, part.gain.count, Int(available * VocalPart.frameRate))
        let width = 40
        guard frames >= width else { return nil }
        let candidates = stride(from: 0, through: frames - width, by: width).filter { start in
            let range = start..<(start+width)
            return range.lazy.filter { part.f0[$0] >= 65 && part.f0[$0] <= 1300 && part.gain[$0] > 0.05 }.count >= 28
        }
        let n = min(48, candidates.count)
        guard n >= 4, !Task.isCancelled,
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(0.4 * rate)),
              let singer = VocalStreamer.makeSinger(part, voice: voice) else { return nil }
        defer { idtap_klatt_sing_free(singer) }
        let trim = Double(idtap_vocal_trim())
        var offsets = [Double](), voicePeak = 0.0, recordingPeak = 0.0
        var synth = [Double](repeating: 0, count: Int(0.4 * VocalStreamer.voiceRate))
        var mix = [Double](repeating: 0, count: Int(buf.frameCapacity))
        let channels = Int(file.processingFormat.channelCount)
        guard channels > 0 else { return nil }
        for i in 0..<n {
            if Task.isCancelled { return nil }
            let start = candidates[(2*i+1) * candidates.count / (2*n)]
            let t = Double(start) / VocalPart.frameRate
            let pitch = part.f0[start..<(start+width)]
            file.framePosition = AVAudioFramePosition(((t + offset) * rate).rounded())
            do { try file.read(into: buf, frameCount: buf.frameCapacity) } catch { continue }
            guard buf.frameLength == buf.frameCapacity, let data = buf.floatChannelData else { continue }
            for j in mix.indices {
                var sum = 0.0
                for channel in 0..<channels {
                    let value = Double(data[channel][j])
                    sum += value
                    recordingPeak = max(recordingPeak, abs(value))
                }
                mix[j] = sum / Double(channels)
            }
            guard let reference = energy(mix, rate: rate, pitches: pitch, periodic: true) else { continue }
            guard idtap_klatt_sing_seek(singer, t) >= 0 else { continue }
            let rc = synth.withUnsafeMutableBufferPointer {
                idtap_klatt_sing_render(singer, $0.baseAddress, $0.count)
            }
            guard rc >= 0 else { continue }
            for j in synth.indices {
                synth[j] *= trim
                voicePeak = max(voicePeak, abs(synth[j]))
            }
            guard let rendered = energy(synth, rate: VocalStreamer.voiceRate, pitches: pitch, periodic: false) else { continue }
            offsets.append(10 * log10(reference / rendered))
        }
        return balance(offsets, voicePeak: voicePeak, recordingPeak: recordingPeak)
    }
}
