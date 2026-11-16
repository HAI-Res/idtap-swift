import XCTest
@testable import IDTAPCore

final class PitchNotationTests: XCTestCase {
    private func pitch(_ swara: Int, raised: Bool = true, oct: Int = 0, sa: Double = 246.94) -> Pitch {
        Pitch(swara: swara, oct: oct, raised: raised, fundamental: sa)
    }
    private let en = ["en-US"]

    func testLatinSargamIsTheWebsLetters() {
        let n = PitchNotation(system: .sargam, language: .latin)
        XCTAssertEqual(n.name(pitch(0)), "S")
        XCTAssertEqual(n.name(pitch(1, raised: false)), "r")
        XCTAssertEqual(n.name(pitch(3, raised: true)), "M")
        XCTAssertEqual(n.name(pitch(0, oct: 1), octave: true), "S\u{0307}")
    }

    func testDevanagariSargamMarksKomalAndTivra() {
        let n = PitchNotation(system: .sargam, language: .devanagari)
        XCTAssertEqual(n.name(pitch(0)), "सा")
        XCTAssertEqual(n.name(pitch(1, raised: false)), "रे\u{0952}")
        XCTAssertEqual(n.name(pitch(3, raised: true)), "म\u{0951}")
        XCTAssertEqual(n.name(pitch(4)), "प")
    }

    func testAutomaticFollowsTheMacsLanguage() {
        let auto = PitchNotation(system: .sargam, language: .automatic)
        XCTAssertEqual(auto.name(pitch(0), preferredLanguages: ["hi-IN"]), "सा")
        XCTAssertEqual(auto.name(pitch(0), preferredLanguages: ["bn"]), "সা")
        XCTAssertEqual(auto.name(pitch(0), preferredLanguages: ["en-US"]), "S")
        let carnatic = PitchNotation(system: .carnatic, language: .automatic)
        XCTAssertEqual(carnatic.name(pitch(1, raised: false), preferredLanguages: ["ta-IN"]), "ரி₁")
        XCTAssertEqual(carnatic.name(pitch(1, raised: false), preferredLanguages: ["fr"]), "R1")
        let western = PitchNotation(system: .western, language: .automatic)
        XCTAssertEqual(western.name(pitch(4), preferredLanguages: ["de-DE"]), "Fis", "Pa above Sa = B3 is F♯4")
        XCTAssertEqual(western.name(pitch(6), preferredLanguages: ["de-DE"]), "B", "Ni is A♯4, German B")
        XCTAssertEqual(western.name(pitch(0), preferredLanguages: ["de-DE"]), "H")
        XCTAssertEqual(western.name(pitch(0), preferredLanguages: ["fr-FR"]), "Si")
    }

    func testCarnaticNamesTheTwelvePositions() {
        let n = PitchNotation(system: .carnatic, language: .latin)
        let names = [(0, true), (1, false), (1, true), (2, false), (2, true), (3, false), (3, true), (4, true), (5, false), (5, true), (6, false), (6, true)]
            .map { n.name(pitch($0.0, raised: $0.1), preferredLanguages: en) }
        XCTAssertEqual(names, ["S", "R1", "R2", "G2", "G3", "M1", "M2", "P", "D1", "D2", "N2", "N3"])
    }

    func testWesternNamesComeFromTheFrequency() {
        let n = PitchNotation(system: .western, language: .english)
        XCTAssertEqual(n.name(pitch(0), octave: true), "B3")
        XCTAssertEqual(n.name(pitch(0, sa: 261.63), octave: true), "C4")
        XCTAssertEqual(n.name(pitch(4, sa: 261.63), octave: true), "G4")
        XCTAssertEqual(PitchNotation(system: .western, language: .japanese).name(pitch(0, sa: 261.63)), "ハ")
    }

    func testDegreesAndNumbersCountFromSa() {
        XCTAssertEqual(PitchNotation(system: .degree).name(pitch(2, raised: false)), "♭3")
        XCTAssertEqual(PitchNotation(system: .number).name(pitch(6)), "11")
        XCTAssertEqual(PitchNotation(system: .solfege).name(pitch(4)), "Sol")
    }

    func testDisplayLabelsCarryTheirPitch() {
        let d = DisplayDescription.build(EditFixtures.sitarPiece())
        XCTAssertFalse(d.sargamLines.isEmpty)
        XCTAssertTrue(d.sargamLines.allSatisfy { $0.pitch != nil })
        let labels = d.markers.filter { $0.kind == .sargamLabel }
        XCTAssertFalse(labels.isEmpty)
        XCTAssertTrue(labels.allSatisfy { $0.pitch?.sargamLetter == $0.text })
    }
}
