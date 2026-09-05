import XCTest
@testable import IDTAPCore

final class DisplayDescriptionTests: XCTestCase {

    private func piece() -> Piece {
        let raga = Raga(fundamental: 240)
        let r = raga.stratifiedRatios
        let sa = Pitch(swara: 0, fundamental: 240, ratios: r)
        let pa = Pitch(swara: 4, fundamental: 240, ratios: r)
        let t0 = Trajectory(id: 0, pitches: [sa], durTot: 1)
        let t1 = Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240)
        let t2 = Trajectory(id: 1, pitches: [sa, pa], durTot: 1.5,
                            articulations: ["0.00": Articulation(name: "pluck"),
                                            "0.50": Articulation(name: "slide")])
        var p0 = Phrase(trajectories: [t0, t1, t2], chikaris: ["1.00": Chikari(fundamental: 240)], raga: raga)
        p0.isSectionStart = true
        let p1 = Phrase(trajectories: [Trajectory(id: 0, pitches: [pa], durTot: 2)], raga: raga)
        let meter = Meter(hierarchy: [.count(2), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        return Piece(phrases: [p0, p1], raga: raga, instrumentation: [.sitar], meters: [meter])
    }

    func testSamplingMatchesMakeTrajData() {
        let d = DisplayDescription.build(piece())
        XCTAssertEqual(d.duration, 5, accuracy: 1e-9)
        let main = d.trajectories.filter { $0.string == 0 }
        XCTAssertEqual(main.count, 4)
        XCTAssertEqual(main.map(\.isSilent), [false, true, false, false])
        XCTAssertTrue(main[1].points.isEmpty)
        // round(1 / 0.01) = 100 points, linSpaced from start to end inclusive.
        XCTAssertEqual(main[0].points.count, 100)
        XCTAssertEqual(main[0].points.first!.t, 0, accuracy: 1e-12)
        XCTAssertEqual(main[0].points.last!.t, 1, accuracy: 1e-12)
        XCTAssertEqual(main[0].points[1].t - main[0].points[0].t, 1.0 / 99.0, accuracy: 1e-12)
        XCTAssertEqual(main[0].points[0].lf, log2(240), accuracy: 1e-9)
        XCTAssertEqual(main[2].points.count, 150)
        XCTAssertEqual(main[2].points.first!.t, 1.5, accuracy: 1e-12)
        XCTAssertEqual(main[2].points.last!.lf,
                       piece().phraseGrid[0][0].trajectories[2].compute(1, logScale: true), accuracy: 1e-9)
        XCTAssertEqual(main[3].points.first!.t, 3, accuracy: 1e-12)
        // The synthesised silent second string is described too, silent.
        let second = d.trajectories.filter { $0.string == 1 }
        XCTAssertEqual(second.count, 2)
        XCTAssertTrue(second.allSatisfy(\.isSilent))
    }

    func testMarkers() {
        let d = DisplayDescription.build(piece())
        func times(_ kind: DisplayDescription.Marker.Kind) -> [Double] {
            d.markers.filter { $0.kind == kind }.map(\.time)
        }
        XCTAssertEqual(times(.phraseDivision), [0, 3])
        XCTAssertEqual(times(.sectionStart), [0])
        XCTAssertEqual(times(.chikari), [1])
        XCTAssertEqual(times(.pluck), [0, 1.5, 3])
        XCTAssertEqual(times(.slide), [2.25])
        let slide = d.markers.first { $0.kind == .slide }!
        XCTAssertEqual(slide.logFreq!, piece().phraseGrid[0][0].trajectories[2].compute(0.5, logScale: true), accuracy: 1e-9)
        XCTAssertEqual(times(.meterPulse).count, 4)
        XCTAssertEqual(d.markers, d.markers.sorted { $0.time < $1.time })
    }

    func testSargamLinesSpanTheSpectrogramRange() {
        let lines = DisplayDescription.sargamLines(Raga(fundamental: 240))
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy { $0.logFreq >= log2(75) && $0.logFreq <= log2(2400) })
        XCTAssertTrue(lines.contains { $0.label == "S" && abs($0.logFreq - log2(240)) < 1e-9 && $0.rank == 0 })
        XCTAssertTrue(lines.contains { $0.label == "P" && $0.rank == 1 })
        XCTAssertEqual(lines, lines.sorted { $0.logFreq < $1.logFreq })
    }

    func testVocalMarkers() {
        let raga = Raga()
        let t = Trajectory(id: 0, pitches: [Pitch()], durTot: 1, instrumentation: .vocalM,
                           vowel: "ā", startConsonant: "ka", endConsonant: "ta")
        let piece = Piece(phrases: [Phrase(trajectories: [t], raga: raga, instrumentation: ["Vocal (M)"])],
                          raga: raga, instrumentation: [.vocalM])
        let d = DisplayDescription.build(piece)
        XCTAssertEqual(d.markers.filter { $0.kind == .vowel }.map(\.text), ["ā"])
        XCTAssertEqual(d.markers.filter { $0.kind == .consonant }.map { ($0.text!, $0.time) }.map(\.0), ["ka", "ta"])
        XCTAssertEqual(d.trajectories.count, 1, "monophonic: one string")
    }
}
