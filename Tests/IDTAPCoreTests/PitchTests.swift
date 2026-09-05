import XCTest
@testable import IDTAPCore

/// Ported from `idtap-platform/src/ts/tests/pitch.test.ts`.
final class PitchTests: XCTestCase {

    func testDefaultPitch() {
        let p = Pitch()
        XCTAssertEqual(p.swara, 0)
        XCTAssertEqual(p.oct, 0)
        XCTAssertTrue(p.raised)
        XCTAssertEqual(p.fundamental, 261.63)
        XCTAssertEqual(p.logOffset, 0)
        XCTAssertEqual(p.frequency, 261.63)
        XCTAssertEqual(p.nonOffsetFrequency, 261.63)
        XCTAssertEqual(p.logFreq, log2(261.63))
        XCTAssertEqual(p.sargamLetter, "S")
        XCTAssertEqual(p.octavedSargamLetter, "S")
        XCTAssertEqual(p.numberedPitch, 0)
        XCTAssertEqual(p.chroma, 0)
        XCTAssertEqual(p.toJSON().serialized(),
                       #"{"logOffset":0,"oct":0,"raised":true,"swara":0}"#)
    }

    func testSwaraInputAcceptsNamesLettersAndNumbers() throws {
        for spelling in ["sa", "Sa", "s", "S"] {
            XCTAssertEqual(Pitch.swaraIndex(spelling), 0, spelling)
        }
        for spelling in ["dha", "d", "DHA"] {
            XCTAssertEqual(Pitch.swaraIndex(spelling), 5, spelling)
        }
        XCTAssertNil(Pitch.swaraIndex("zz"))
        XCTAssertEqual(try Pitch(swara: "ni", raised: false).sargamLetter, "n")
    }

    /// Chromatic sweep of the 12-TET default: the frequency, letter and chroma of every degree.
    func testChromaticDegrees() {
        let cases: [(Int, Bool, Double, String, Int)] = [
            (0, true, 261.63, "S", 0),
            (1, false, 277.19, "r", 1),
            (1, true, 293.67, "R", 2),
            (2, false, 311.13, "g", 3),
            (2, true, 329.63, "G", 4),
            (3, false, 349.23, "m", 5),
            (3, true, 369.99, "M", 6),
            (4, true, 392.00, "P", 7),
            (5, false, 415.31, "d", 8),
            (5, true, 440.00, "D", 9),
            (6, false, 466.17, "n", 10),
            (6, true, 493.89, "N", 11),
        ]
        for (swara, raised, freq, letter, chroma) in cases {
            let p = Pitch(swara: swara, raised: raised)
            // The reference table is the rounded A440 chart; 2^(n/12) drifts from it by ~1 cent.
            XCTAssertEqual(p.frequency, freq, accuracy: 0.02, letter)
            XCTAssertEqual(p.sargamLetter, letter)
            XCTAssertEqual(p.chroma, chroma, letter)
            XCTAssertEqual(p.numberedPitch, chroma, letter)
        }
    }

    /// sa and pa have no lowered variant; the constructor overrides `raised` regardless of input.
    func testSaAndPaForceRaised() {
        XCTAssertTrue(Pitch(swara: 0, raised: false).raised)
        XCTAssertTrue(Pitch(swara: 4, raised: false).raised)
        XCTAssertFalse(Pitch(swara: 1, raised: false).raised)
    }

    func testOctavesAndLogOffset() {
        XCTAssertEqual(Pitch(swara: 0, oct: 1).frequency, 261.63 * 2, accuracy: 1e-9)
        XCTAssertEqual(Pitch(swara: 0, oct: -2).frequency, 261.63 / 4, accuracy: 1e-9)
        XCTAssertEqual(Pitch(swara: 0, oct: -3).numberedPitch, -36)
        XCTAssertEqual(Pitch(swara: 0, oct: -1).chroma, 0)
        XCTAssertEqual(Pitch(swara: 6, oct: -1).chroma, 11)

        let bent = Pitch(swara: 0, logOffset: 0.15)
        XCTAssertEqual(bent.frequency, 261.63 * pow(2, 0.15), accuracy: 1e-9)
        XCTAssertEqual(bent.nonOffsetFrequency, 261.63, accuracy: 1e-9)
        XCTAssertEqual(bent.logFreq - bent.nonOffsetLogFreq, 0.15, accuracy: 1e-12)
    }

    func testOctaveDiacritics() {
        XCTAssertEqual(Pitch(swara: 0, oct: 1).octavedSargamLetter, "S\u{0307}")
        XCTAssertEqual(Pitch(swara: 0, oct: -1).octavedSargamLetter, "S\u{0323}")
        XCTAssertEqual(Pitch(swara: 0, oct: 3).octavedSargamLetter, "S\u{20DB}")
    }

    func testFromPitchNumberRoundTrips() {
        for n in -24...24 {
            let p = Pitch.fromPitchNumber(n)
            XCTAssertEqual(p.numberedPitch, n, "pitchNumber \(n)")
        }
    }

    func testThreadedContextWinsOverEmbedded() throws {
        // A legacy pitch that embeds 12-TET at 261.63, loaded inside a 246 Hz just-intonation
        // raga: the piece's context must win, or you get the Yaman bug.
        let json = try JSONValue.parse("""
        {"swara":2,"raised":true,"oct":0,"logOffset":0,"fundamental":261.63,
         "ratios":[1,[1.05,1.12],[1.18,1.26],[1.33,1.41],1.49,[1.58,1.68],[1.78,1.88]]}
        """)
        let embedded = Pitch.fromJSON(json)
        XCTAssertEqual(embedded.frequency, 1.26 * 261.63, accuracy: 1e-9)

        let threaded = Pitch.fromJSON(json, ratios: Pitch.defaultRatios, fundamental: 246)
        XCTAssertEqual(threaded.frequency, pow(2, 4.0 / 12) * 246, accuracy: 1e-9)
    }

    func testUnknownKeysSurviveARoundTrip() throws {
        let json = try JSONValue.parse(#"{"swara":1,"raised":false,"oct":0,"mysteryField":7}"#)
        let p = Pitch.fromJSON(json)
        XCTAssertEqual(p.toJSON()["mysteryField"]?.doubleValue, 7)
    }
}
