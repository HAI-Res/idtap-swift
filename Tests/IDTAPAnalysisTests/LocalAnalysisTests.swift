import AVFoundation
import XCTest
import IDTAPCanvas
@testable import IDTAPAnalysis

final class LocalAnalysisTests: XCTestCase {
    func tone(_ hz: [Double], seconds: Double, rate: Double, amp: Float = 0.3) -> [Float] {
        let n = Int(seconds * rate)
        return (0..<n).map { i in hz.reduce(Float(0)) { $0 + amp * Float(sin(2 * .pi * $1 * Double(i) / rate)) } }
    }

    /// The row a frequency lands on (row 0 = the top, 2400 Hz).
    func row(of hz: Double, rows: Int) -> Int { rows - 1 - Int((72 * log2(hz / 75)).rounded()) }

    /// The loudest row of a column of the unscaled magnitudes.
    func peakRow(_ m: (rows: Int, cols: Int, values: [Float]), column c: Int, in range: ClosedRange<Int>? = nil) -> Int {
        var best = 0, bestV = -Float.greatestFiniteMagnitude
        for r in range ?? 0...(m.rows - 1) where m.values[r * m.cols + c] > bestV { bestV = m.values[r * m.cols + c]; best = r }
        return best
    }

    func testSpectrogramShapeMatchesTheServer() {
        let x = tone([220], seconds: 3, rate: LocalAnalysis.cqRate)
        let s = LocalAnalysis.spectrogram(samples: x, duration: 3)
        XCTAssertEqual(s.rows, 361)                                          // 75–2400 Hz at 72 per octave
        XCTAssertEqual(Double(s.cols), 3 / LocalAnalysis.columnSeconds, accuracy: 3)
        XCTAssertEqual(s.bytes.count, s.rows * s.cols)
        XCTAssertEqual(s.logFreqMin, log2(75), accuracy: 1e-9)
        XCTAssertEqual(s.logFreqMax, log2(2400), accuracy: 1e-9)
    }

    func testToneLandsOnItsRow() {
        for hz in [110.0, 220, 440, 1000, 2000] {
            let m = LocalAnalysis.magnitudes(samples: tone([hz], seconds: 2, rate: LocalAnalysis.cqRate))
            XCTAssertEqual(peakRow(m, column: m.cols / 2), row(of: hz, rows: m.rows), accuracy: 1, "\(hz) Hz")
        }
    }

    func testTwoTonesShowBoth() {
        let m = LocalAnalysis.magnitudes(samples: tone([150, 1200], seconds: 2, rate: LocalAnalysis.cqRate))
        let mid = m.cols / 2, split = row(of: 425, rows: m.rows)
        XCTAssertEqual(peakRow(m, column: mid, in: 0...split), row(of: 1200, rows: m.rows), accuracy: 1)
        XCTAssertEqual(peakRow(m, column: mid, in: split...(m.rows - 1)), row(of: 150, rows: m.rows), accuracy: 1)
    }

    func testPitchOfASteadyTone() {
        for hz in [90.0, 146.8, 220, 523.3, 1100] {
            let p = LocalAnalysis.pitch(samples: tone([hz, 2 * hz], seconds: 1.5, rate: LocalAnalysis.pitchRate))
            let voiced = p.hz.filter { $0 > 0 }.sorted()
            XCTAssertGreaterThan(Double(voiced.count), 0.9 * Double(p.hz.count), "\(hz) Hz voiced")
            XCTAssertEqual(Double(voiced[voiced.count / 2]), hz, accuracy: hz * 0.005, "\(hz) Hz")
        }
    }

    func testSilenceHasNoPitch() {
        var x = [Float](repeating: 0, count: Int(LocalAnalysis.pitchRate))
        x += tone([200], seconds: 1, rate: LocalAnalysis.pitchRate)
        let p = LocalAnalysis.pitch(samples: x)
        let firstHalf = p.hz.prefix(p.hz.count / 2 - 4)
        XCTAssertTrue(firstHalf.allSatisfy { $0 == 0 })
    }

    func testGlideIsOneLineAndAJumpSplits() {
        let rate = LocalAnalysis.pitchRate
        func glide(_ f0: Double, _ f1: Double, seconds: Double) -> [Float] {
            var phase = 0.0
            return (0..<Int(seconds * rate)).map { i in
                let f = f0 * pow(f1 / f0, Double(i) / (seconds * rate))
                phase += 2 * .pi * f / rate
                return 0.3 * Float(sin(phase))
            }
        }
        let g = LocalAnalysis.pitch(samples: glide(200, 400, seconds: 2))
        let gm = LocalAnalysis.melograph(hz: g.hz, frameSeconds: g.frameSeconds)
        XCTAssertEqual(gm.chunks.count, 1, "a glide is one line")
        let j = LocalAnalysis.pitch(samples: tone([200], seconds: 1, rate: rate) + tone([300], seconds: 1, rate: rate))
        let jm = LocalAnalysis.melograph(hz: j.hz, frameSeconds: j.frameSeconds)
        XCTAssertGreaterThanOrEqual(jm.chunks.count, 2, "a jump of a fifth splits the line")
        XCTAssertEqual(jm.chunks.first!.first!.lf, log2(200), accuracy: 0.01)
        XCTAssertEqual(jm.chunks.last!.last!.lf, log2(300), accuracy: 0.01)
        XCTAssertEqual(jm.chunks.last!.last!.t, 2, accuracy: 0.1)
    }

    func testDecodesAStereoFileAtTheAskedRate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        do {                                                                 // (the file closes when it goes)
            let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100 * 2)!
            buf.frameLength = 44100 * 2
            for c in 0..<2 { for i in 0..<Int(buf.frameLength) { buf.floatChannelData![c][i] = 0.3 * Float(sin(2 * .pi * 220 * Double(i) / 44100)) } }
            try file.write(from: buf)
        }
        let x = try LocalAnalysis.monoSamples(of: url, sampleRate: 11025)
        XCTAssertEqual(Double(x.count), 2 * 11025, accuracy: 64)
        let r = try LocalAnalysis.analyse(url: url)
        XCTAssertEqual(r.duration, 2, accuracy: 0.01)
        XCTAssertEqual(r.melograph.chunks.count, 1)
        XCTAssertEqual(r.melograph.chunks[0].map(\.lf).sorted()[r.melograph.chunks[0].count / 2], log2(220), accuracy: 0.005)
    }

    /// A voice on the right channel only is still heard: the channels are averaged, not dropped.
    func testStereoChannelsAreMixedNotDropped() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100)!
            buf.frameLength = 44100
            for i in 0..<Int(buf.frameLength) {
                buf.floatChannelData![0][i] = 0
                buf.floatChannelData![1][i] = 0.4 * Float(sin(2 * .pi * 220 * Double(i) / 44100))
            }
            try file.write(from: buf)
        }
        let x = try LocalAnalysis.monoSamples(of: url, sampleRate: 11025)
        let peak = x.dropFirst(100).dropLast(100).map(abs).max() ?? 0
        XCTAssertEqual(peak, 0.2, accuracy: 0.02)                            // (0 + 0.4) / 2
    }

    /// Shorter than one window plus the longest lag: no frames, and no out-of-bounds read.
    func testPitchOfAVeryShortInputIsEmpty() {
        for n in [0, 10, 551, 700, 805] {
            XCTAssertTrue(LocalAnalysis.pitch(samples: [Float](repeating: 0.1, count: n)).hz.isEmpty, "\(n) samples")
        }
    }

    /// The analysis grows in proportion to the recording: 10 minutes costs about 10× one minute.
    /// A ratio rather than a time limit, so a slow or busy machine (CI) doesn't fail it; anything
    /// quadratic would be about 100×.
    func testTenMinutesCostAboutTenTimesOne() {
        func cost(minutes: Double) -> Double {
            let cq = tone([196, 392, 588], seconds: minutes * 60, rate: LocalAnalysis.cqRate, amp: 0.1)
            let px = tone([196, 392, 588], seconds: minutes * 60, rate: LocalAnalysis.pitchRate, amp: 0.1)
            let t0 = Date()
            let s = LocalAnalysis.spectrogram(samples: cq, duration: minutes * 60)
            let p = LocalAnalysis.pitch(samples: px)
            let t = Date().timeIntervalSince(t0)
            print("\(Int(minutes)) min: spectrogram \(s.rows)×\(s.cols), pitch \(p.hz.count) frames, \(String(format: "%.2f", t)) s")
            return t
        }
        _ = cost(minutes: 1)                                        // warm-up (FFT setup, page faults)
        let one = cost(minutes: 1), ten = cost(minutes: 10)
        XCTAssertLessThan(ten / one, 25, "10 min took \(ten) s, 1 min \(one) s")
    }
}
