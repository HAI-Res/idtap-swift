import AVFoundation
import Foundation
import IDTAPAudio

/// Renders the synthetic demo score offline through the same engine the device uses and writes
/// a 48 kHz mono WAV — an audible artefact for judging the synths without the UI.
enum DemoRender {
    static func write(to url: URL, seconds: Double) {
        do {
            let engine = try AudioEngine()
            let piece = DemoPiece.make()
            engine.load(score: piece.score)
            engine.setMasterGain(0.8)
            engine.setMetronome(enabled: true)
            let samples = engine.renderOffline(duration: seconds)
            guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: engine.sampleRate, channels: 1, interleaved: false),
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else {
                FileHandle.standardError.write(Data("render: format failure\n".utf8)); return
            }
            buf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { src in
                buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
            }
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: engine.sampleRate,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ])
            try file.write(from: buf)
            let peak = samples.reduce(0) { max($0, abs($1)) }
            FileHandle.standardError.write(Data("render: wrote \(url.path) (\(samples.count) samples, peak \(peak))\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("render: \(error)\n".utf8))
        }
    }
}
