import AVFoundation
import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class VocalLevelMatchTests: XCTestCase {
    func testMedianAndHeadroom() throws {
        let m = try XCTUnwrap(VocalLevelMatch.balance([-45, 14, 15, 16, 44], voicePeak: 0.33, recordingPeak: 1))
        XCTAssertEqual(m.differenceDB, 15)
        XCTAssertEqual(20 * log10(m.voiceGain / m.recordingGain), 15, accuracy: 0.001)
        XCTAssertLessThanOrEqual(m.voiceGain, 2)
        XCTAssertLessThanOrEqual(0.33 * m.voiceGain + m.recordingGain, 0.901)
        let hot = try XCTUnwrap(VocalLevelMatch.balance([80, 80, 80, 80], voicePeak: 1, recordingPeak: 1))
        XCTAssertEqual(hot.differenceDB, 24)
    }

    func testInsufficientOrUnstableEvidence() {
        for values in [[0, 1, 2, Double.nan], [-25, -22, 1, 15, 21]] {
            XCTAssertNil(VocalLevelMatch.balance(values, voicePeak: 1, recordingPeak: 1))
        }
        XCTAssertNil(VocalLevelMatch.energy(Array(repeating: 0, count: 4410), rate: 44100,
                                            pitches: Array(repeating: 220, count: 10)[...], periodic: true))
    }

    func testMeasuredKlattLevelAndExcerptOffset() throws {
        let part = VocalPart(f0: Array(repeating: 220, count: 601), gain: Array(repeating: 1, count: 601),
                             spans: [VocalSpan(start: 0, end: 6, vowel: "a")], female: false)
        let sampleRate = 44100.0
        let dry = VocalStreamer.renderClip(part, voice: nil, sampleRate: sampleRate)
        XCTAssertEqual(dry.count, 264600)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(dry.count * 2)))
            buffer.frameLength = buffer.frameCapacity
            let data = try XCTUnwrap(buffer.floatChannelData)
            for ch in 0..<2 {
                for i in dry.indices {
                    data[ch][i] = 0
                    data[ch][i + dry.count] = dry[i] * idtap_vocal_trim() * 2
                }
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        XCTAssertNil(VocalLevelMatch.measure(part: part, voice: nil, recording: url))
        XCTAssertNil(VocalLevelMatch.measure(part: part, voice: nil, recording: url, offset: 6, length: 1))
        let result = try XCTUnwrap(VocalLevelMatch.measure(part: part, voice: nil, recording: url, offset: 6))
        XCTAssertEqual(result.differenceDB, 6.02, accuracy: 1)
    }
}
