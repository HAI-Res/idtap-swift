import XCTest
@testable import IDTAPCore

/// Conformance against the idtap-contract golden fixtures — the Swift model is the third
/// implementation of this data model, so drift is the risk this file exists to catch.
/// Mirrors `idtap-platform/src/ts/tests/contract-conformance.test.ts`.
final class ContractConformanceTests: XCTestCase {

    func testContractFixturesArePresent() {
        if Contract.isRequired {
            XCTAssertTrue(Contract.isPresent,
                          "REQUIRE_CONTRACT=1 but no fixtures at \(Contract.directory.path)")
        }
    }

    func testPitchConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("pitch")
        XCTAssertFalse(fixtures.isEmpty)
        for fx in fixtures {
            let p = Pitch.fromJSON(fx.json["pitchJson"] ?? .object([:]),
                                   ratios: fx.contextRatios,
                                   fundamental: fx.contextFundamental)
            let e = fx.expected
            assertRelativelyEqual(p.frequency, e["frequency"]?.doubleValue ?? .nan, fx.tolerance,
                                  "\(fx.name) frequency")
            assertRelativelyEqual(p.logFreq, e["logFreq"]?.doubleValue ?? .nan, fx.tolerance,
                                  "\(fx.name) logFreq")
            XCTAssertEqual(p.numberedPitch, e["numberedPitch"]?.intValue, "\(fx.name) numberedPitch")
            XCTAssertEqual(p.chroma, e["chroma"]?.intValue, "\(fx.name) chroma")
            XCTAssertEqual(p.sargamLetter, e["sargamLetter"]?.stringValue, "\(fx.name) sargamLetter")
        }
    }

    func testRagaConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("raga")
        XCTAssertFalse(fixtures.isEmpty)
        for fx in fixtures {
            let raga = Raga.fromJSON(fx.json["ragaJson"] ?? .object([:]))
            let got = raga.stratifiedRatios.flatMap(\.flattened)
            assertRelativelyEqual(got, flattenNumbers(fx.expected["stratifiedRatios"]),
                                  fx.tolerance, "\(fx.name) stratifiedRatios")
            XCTAssertEqual(raga.fundamental, fx.expected["fundamental"]?.doubleValue,
                           "\(fx.name) fundamental")
        }
    }
}
