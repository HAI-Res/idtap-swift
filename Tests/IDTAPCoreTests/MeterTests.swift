import XCTest
@testable import IDTAPCore

/// Meter construction and queries, checked against golden values dumped from the reference
/// implementation (`idtap-platform/src/js/meter.ts`) — see `MeterGolden`.
final class MeterTests: XCTestCase {

    private func meter(named name: String) -> Meter? {
        switch name {
        case "default-4x4":
            return Meter(hierarchy: [.count(4), .count(4)], startTime: 0, tempo: 60, repetitions: 1)
        case "tintal-1rep":
            return Meter(hierarchy: [.segments([4, 4, 4, 4]), .count(4)], startTime: 1.5, tempo: 120, repetitions: 1)
        case "tintal-3rep":
            return Meter(hierarchy: [.segments([4, 4, 4, 4]), .count(4)], startTime: 0, tempo: 90, repetitions: 3)
        case "jhoomra":
            return Meter(hierarchy: [.segments([3, 4, 3, 4]), .count(4)], startTime: 0.25, tempo: 45, repetitions: 2)
        case "rupak-three-layer":
            return Meter(hierarchy: [.count(3), .count(2), .count(2)], startTime: 0, tempo: 100, repetitions: 2)
        case "ektal":
            return Meter(hierarchy: [.segments([2, 2, 2, 2, 2, 2]), .count(4)], startTime: 0, tempo: 60, repetitions: 1)
        case "segmented-second-layer":
            return Meter(hierarchy: [.count(4), .segments([2, 3])], startTime: 0, tempo: 60, repetitions: 1)
        case "single-layer":
            return Meter(hierarchy: [.segments([3, 3])], startTime: 2, tempo: 72, repetitions: 2)
        case let n where n.hasPrefix("tala-"):
            return Meter.fromTala(String(n.dropFirst(5)), startTime: 0.5, tempo: 80, repetitions: 2)
        default:
            return nil
        }
    }

    private func assertMatches(_ m: Meter, _ c: JSONValue, _ name: String) {
        XCTAssertEqual(m.cycleDur, c.double("cycleDur"), "\(name) cycleDur")
        XCTAssertEqual(m.durTot, c.double("durTot"), "\(name) durTot")
        XCTAssertEqual(m.getPulsesPerCycle(), c.int("pulsesPerCycle"), "\(name) pulsesPerCycle")
        XCTAssertEqual(m.pulseStructures.map(\.count),
                       (c.array("layerSizes") ?? []).compactMap(\.intValue), "\(name) layer sizes")

        let wantSizes = (c.array("psSizes") ?? []).map { ($0.arrayValue ?? []).compactMap(\.intValue) }
        XCTAssertEqual(m.pulseStructures.map { $0.map(\.size) }, wantSizes, "\(name) ps sizes")

        for (layer, want) in (c.array("psStartTimes") ?? []).enumerated() {
            assertRelativelyEqual(m.pulseStructures[layer].map(\.startTime),
                                  (want.arrayValue ?? []).compactMap(\.doubleValue),
                                  1e-12, "\(name) layer \(layer) startTimes")
        }
        for (layer, want) in (c.array("psTempos") ?? []).enumerated() {
            assertRelativelyEqual(m.pulseStructures[layer].map(\.tempo),
                                  (want.arrayValue ?? []).compactMap(\.doubleValue),
                                  1e-12, "\(name) layer \(layer) tempos")
        }

        XCTAssertEqual(m.allPulses.count, c.int("allPulseCount"), "\(name) pulse count")
        assertRelativelyEqual(m.realTimes, (c.array("realTimes") ?? []).compactMap(\.doubleValue),
                              1e-12, "\(name) realTimes")
        XCTAssertEqual(m.allPulses.map(\.lowestLayer),
                       (c.array("lowestLayers") ?? []).map(\.intValue), "\(name) lowestLayers")
        XCTAssertEqual(m.allPulses.map(\.corporeal),
                       (c.array("corporeal") ?? []).compactMap(\.boolValue), "\(name) corporeal")
        assertRelativelyEqual(m.matraPulses.map(\.realTime),
                              (c.array("matraTimes") ?? []).compactMap(\.doubleValue),
                              1e-12, "\(name) matra times")
        assertRelativelyEqual(m.relCorpLims, (c.array("relCorpLims") ?? []).compactMap(\.doubleValue),
                              1e-12, "\(name) relCorpLims")
        assertRelativelyEqual(m.propCorpLims, (c.array("propCorpLims") ?? []).compactMap(\.doubleValue),
                              1e-12, "\(name) propCorpLims")
        XCTAssertEqual(m.vibhaga.map(\.json), (c.array("vibhaga") ?? []), "\(name) vibhaga")
    }

    func testConstructionMatchesTheReferenceImplementation() throws {
        let g = try JSONValue.parse(MeterGolden.json)
        let cases = g["cases"]?.arrayValue ?? []
        XCTAssertEqual(cases.count, 14)
        var covered = 0
        for c in cases {
            let name = c.string("name") ?? "?"
            guard let m = meter(named: name) else { continue }  // "reloaded-tintal" is below
            assertMatches(m, c, name)
            covered += 1
        }
        XCTAssertEqual(covered, 13)
    }

    /// The load path: a serialized meter must come back with exactly the pulses it stored.
    func testLoadingASerializedMeter() throws {
        let g = try JSONValue.parse(MeterGolden.json)
        guard let source = g["reloadSource"],
              let want = (g["cases"]?.arrayValue ?? []).first(where: { $0.string("name") == "reloaded-tintal" })
        else { return XCTFail("golden is missing the reload case") }

        let m = Meter.fromJSON(source)
        assertMatches(m, want, "reloaded-tintal")
        XCTAssertEqual(m.startTime, 1)
        XCTAssertEqual(m.tempo, 100)
        XCTAssertEqual(m.repetitions, 2)
    }

    func testRoundTripIsStable() throws {
        let m = Meter(hierarchy: [.segments([4, 4, 4, 4]), .count(4)],
                      startTime: 1, tempo: 100, repetitions: 2,
                      talaName: "Tintal",
                      vibhaga: Meter.talaPresets["Tintal"]!.vibhaga)
        let once = Meter.fromJSON(try JSONValue.parse(m.toJSON().serialized()))
        let twice = Meter.fromJSON(try JSONValue.parse(once.toJSON().serialized()))
        XCTAssertEqual(once, twice)
        XCTAssertEqual(once.uniqueId, m.uniqueId)
        XCTAssertEqual(once.talaName, "Tintal")
        XCTAssertEqual(once.realTimes, m.realTimes)
        XCTAssertEqual(once.allPulses.map(\.uniqueId), m.allPulses.map(\.uniqueId))
    }

    func testTalaPresetsAllBuild() {
        for name in Meter.talaPresets.keys.sorted() {
            guard let m = Meter.fromTala(name, startTime: 0, tempo: 60, repetitions: 1) else {
                return XCTFail("\(name) did not build")
            }
            XCTAssertEqual(m.talaName, name)
            XCTAssertEqual(m.allPulses.count, m.getPulsesPerCycle(), name)
            XCTAssertEqual(m.matraPulses.count, m.hierarchy[0].total, name)
            XCTAssertEqual(m.vibhaga, Meter.talaPresets[name]!.vibhaga, name)
        }
    }

    /// The vibhag indices the metronome uses to pick the lower, fuller click.
    func testVibhagIndices() {
        let tintal = Meter.fromTala("Tintal", startTime: 0, tempo: 60, repetitions: 1)!
        let (indices, matras) = tintal.vibhagIndices
        XCTAssertEqual(matras, 16)
        XCTAssertEqual(indices, [0, 4, 8, 12, 16])

        let jhoomra = Meter.fromTala("Jhoomra", startTime: 0, tempo: 60, repetitions: 1)!
        XCTAssertEqual(jhoomra.vibhagIndices.indices, [0, 3, 7, 10, 14])

        // Keherwa's top level is a plain count, so the tala preset supplies nothing segmented.
        let keherwa = Meter.fromTala("Keherwa", startTime: 0, tempo: 60, repetitions: 1)!
        XCTAssertEqual(keherwa.vibhagIndices.matrasPerCycle, 0)
    }

    func testCorporealLimitsMarkPulsesOutsideTheRange() {
        var m = Meter(hierarchy: [.count(4), .count(4)], startTime: 0, tempo: 60, repetitions: 1)
        XCTAssertEqual(m.allCorporealPulses.count, 16)
        m.limitRealTemporalCorporeality(1.0, 2.0)
        XCTAssertEqual(m.allCorporealPulses.map(\.realTime), [1, 1.25, 1.5, 1.75, 2])
        XCTAssertEqual(m.relCorpLims, [1, 2])
        XCTAssertEqual(m.propCorpLims, [0.25, 0.5])
    }
}
