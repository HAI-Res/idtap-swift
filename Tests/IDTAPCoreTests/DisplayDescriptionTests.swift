import XCTest
@testable import IDTAPCore

final class DisplayDescriptionTests: XCTestCase {

    private static let raga = Raga(fundamental: 240)
    private static func pitch(_ swara: Int, oct: Int = 0) -> Pitch {
        Pitch(swara: swara, oct: oct, fundamental: 240, ratios: raga.stratifiedRatios)
    }

    /// Sitar: phrase 0 = fixed sa 1 s, silent 0.5 s, bend sa→pa 1.5 s (pluck, slide at 0.5),
    /// chikari at 1.0; phrase 1 = fixed pa 2 s with a dampen. Second string: sounding sa in phrase 1.
    private func piece() -> Piece {
        let raga = Self.raga
        let sa = Self.pitch(0), pa = Self.pitch(4)
        let t0 = Trajectory(id: 0, pitches: [sa], durTot: 1)
        let t1 = Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240)
        let t2 = Trajectory(id: 1, pitches: [sa, pa], durTot: 1.5,
                            articulations: ["0.00": Articulation(name: "pluck"),
                                            "0.50": Articulation(name: "slide")])
        var p0 = Phrase(trajectories: [t0, t1, t2], chikaris: ["1.00": Chikari(fundamental: 240)], raga: raga)
        p0.isSectionStart = true
        let t3 = Trajectory(id: 0, pitches: [pa], durTot: 2,
                            articulations: ["0.00": Articulation(name: "pluck", stroke: "d"),
                                            "0.75": Articulation(name: "dampen")])
        let jor = Trajectory(id: 0, pitches: [sa], durTot: 2)
        let p1 = Phrase(raga: raga, trajectoryGrid: [[t3], [jor]])
        let meter = Meter(hierarchy: [.count(2), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        return Piece(phrases: [p0, p1], raga: raga, instrumentation: [.sitar], meters: [meter])
    }

    private func markers(_ d: DisplayDescription, _ kind: DisplayDescription.Marker.Kind) -> [DisplayDescription.Marker] {
        d.markers.filter { $0.kind == kind }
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
        // The second string is timed from its phrase: silent for phrase 0, sounding from 3 s.
        let second = d.trajectories.filter { $0.string == 1 }
        XCTAssertEqual(second.map(\.isSilent), [true, false])
        XCTAssertEqual(second[1].points.first!.t, 3, accuracy: 1e-12)
        XCTAssertEqual(second[1].points.last!.t, 5, accuracy: 1e-12)
    }

    func testTrajectoryStartsFollowTheWebForBothStrings() {
        let p = piece()
        XCTAssertEqual(DisplayDescription.trajectoryStarts(p, track: 0, stringIdx: 0), [0, 1, 1.5, 3])
        XCTAssertEqual(DisplayDescription.trajectoryStarts(p, track: 0, stringIdx: 1), [0, 3])
    }

    func testStructuralMarkers() {
        let d = DisplayDescription.build(piece())
        XCTAssertEqual(markers(d, .phraseDivision).map(\.time), [0, 3])
        XCTAssertEqual(markers(d, .sectionStart).map(\.time), [0])
        XCTAssertEqual(markers(d, .meterPulse).count, 4)
        XCTAssertEqual(d.markers, d.markers.sorted { $0.time < $1.time })
    }

    func testSitarGlyphsArePlacedLikeTheWeb() {
        let p = piece()
        let d = DisplayDescription.build(p)
        let bend = p.phraseGrid[0][0].trajectories[2]
        // Three on the main string plus the jor's default pluck at 3.
        XCTAssertEqual(markers(d, .pluck).map(\.time), [0, 1.5, 3, 3])
        XCTAssertEqual(markers(d, .pluck)[2].text, "d")
        // renderKrintin: the slide arrow sits at the pitch just before the key, and knows its way.
        let slide = markers(d, .slide)
        XCTAssertEqual(slide.map(\.time), [2.25])
        XCTAssertEqual(slide[0].logFreq!, bend.compute(0.49, logScale: true), accuracy: 1e-12)
        XCTAssertEqual(slide[0].text, "up")
        // renderDampener: at the END of the trajectory whatever the key.
        let dampen = markers(d, .dampen)
        XCTAssertEqual(dampen.map(\.time), [5])
        XCTAssertEqual(dampen[0].logFreq!, Self.pitch(4).logFreq, accuracy: 1e-9)
        XCTAssertTrue(markers(d, .krintin).isEmpty, "no krintin-family trajectory here")
    }

    func testKrintinFamilyGetsATick() {
        let raga = Self.raga
        let t = Trajectory(id: 7, pitches: [Self.pitch(0), Self.pitch(2)], durTot: 1)
        let p = Piece(phrases: [Phrase(trajectories: [t], raga: raga)], raga: raga, instrumentation: [.sitar])
        let d = DisplayDescription.build(p)
        let ticks = markers(d, .krintin)
        XCTAssertEqual(ticks.count, 1)
        XCTAssertEqual(ticks[0].time, 0)
        XCTAssertEqual(ticks[0].text, "Krintin")
        XCTAssertEqual(ticks[0].logFreq!, t.compute(0, logScale: true), accuracy: 1e-12)
        // A krintin implies a hammer-off, which the web draws as an arrow just before it.
        let arrows = markers(d, .hammerOff) + markers(d, .hammerOn)
        XCTAssertFalse(arrows.isEmpty)
        for a in arrows {
            let key = (a.time - 0) / t.durTot
            XCTAssertEqual(a.logFreq!, t.compute(max(key - 0.01, 0), logScale: true), accuracy: 1e-12)
        }
    }

    func testNonSitarInstrumentsDrawNoGlyphs() {
        let raga = Self.raga
        let t = Trajectory(id: 0, pitches: [Self.pitch(0)], durTot: 1, instrumentation: .sarod)
        let p = Piece(phrases: [Phrase(trajectories: [t], raga: raga)], raga: raga, instrumentation: [.sarod])
        let d = DisplayDescription.build(p)
        XCTAssertTrue(markers(d, .pluck).isEmpty)
        XCTAssertFalse(markers(d, .sargamLabel).isEmpty, "labels are for every track")
    }

    func testChikariMarkersSitOnTheCurve() {
        let p = piece()
        let d = DisplayDescription.build(p)
        let c = markers(d, .chikari)
        XCTAssertEqual(c.map(\.time), [1])
        // 1.0 s is inside the silent trajectory: the marker sits at the fundamental.
        XCTAssertEqual(c[0].logFreq!, log2(240), accuracy: 1e-12)
        // Move the chikari into the bend and it follows the curve.
        var p2 = p
        p2.phraseGrid[0][0].chikaris = ["2.00": Chikari(fundamental: 240)]
        let c2 = markers(DisplayDescription.build(p2), .chikari)
        let bend = p.phraseGrid[0][0].trajectories[2]
        XCTAssertEqual(c2[0].logFreq!, bend.compute((2.0 - 1.5) / 1.5, logScale: true), accuracy: 1e-12)
    }

    func testSargamLabelsFollowAllDisplaySargam() {
        let p = piece()
        let d = DisplayDescription.build(p)
        let labels = markers(d, .sargamLabel)
        // t0: S at 0 and at 1 (same logFreq → skipped); t2 (a bend has a single segment):
        // S at 1.5 (skipped, still sa), P at its end 3.0; t3: P at 3 and 5 (skipped).
        XCTAssertEqual(labels.map(\.text), ["S", "P"])
        XCTAssertEqual(labels.map(\.time), [0, 3])
        XCTAssertEqual(labels[0].logFreq!, log2(240), accuracy: 1e-12)
        XCTAssertEqual(labels[1].logFreq!, Self.pitch(4).logFreq, accuracy: 1e-12)
        XCTAssertEqual(labels[0].position, 0, "ends of the list default to 'both higher'")
        XCTAssertEqual(labels[1].position, 5, "on a phrase end: above-right")
        XCTAssertNil(markers(d, .pluck)[0].position)
    }

    func testSargamLabelPositionsFromNeighboursAndPhraseEnds() {
        let raga = Self.raga
        // S R G R S in one phrase, then a phrase ending on G.
        let ts = [0, 1, 2, 1, 0].map { Trajectory(id: 0, pitches: [Self.pitch($0)], durTot: 1) }
        let p0 = Phrase(trajectories: ts, raga: raga)
        let p1 = Phrase(trajectories: [Trajectory(id: 0, pitches: [Self.pitch(2)], durTot: 1)], raga: raga)
        let piece = Piece(phrases: [p0, p1], raga: raga, instrumentation: [.sitar])
        let labels = markers(DisplayDescription.build(piece), .sargamLabel)
        XCTAssertEqual(labels.map(\.text), ["S", "R", "G", "R", "S", "G"])
        XCTAssertEqual(labels.map(\.time), [0, 1, 2, 3, 4, 5])
        // S(first)=0; R: last lower, next higher → 2; G: both lower → 1; R: last higher, next
        // lower → 3; S: last higher, next higher → 0; G(last): defaults to 0 but sits on the
        // end of phrase 0 (5 s) → nextHigher → 5.
        XCTAssertEqual(labels.map(\.position), [0, 2, 1, 3, 0, 5])
    }

    func testBols() {
        let d = DisplayDescription.build(piece())
        let bols = markers(d, .bol)
        // Every sitar trajectory is plucked by default with stroke "d", nickname "da".
        XCTAssertEqual(bols.map(\.text), ["da", "da"])
        XCTAssertEqual(bols.map(\.time), [0, 3])
        XCTAssertEqual(bols[1].logFreq!, Self.pitch(4).logFreq, accuracy: 1e-12)
    }

    func testVocalLabels() {
        let raga = Self.raga
        let sa = Self.pitch(0), re = Self.pitch(1)
        let t0 = Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: .vocalM,
                            vowel: "ā", startConsonant: "ka")
        let t1 = Trajectory(id: 0, pitches: [re], durTot: 1, instrumentation: .vocalM, vowel: "ā")
        let t2 = Trajectory(id: 0, pitches: [re], durTot: 1, instrumentation: .vocalM,
                            vowel: "i", endConsonant: "ta")
        let phrase = Phrase(trajectories: [t0, t1, t2], raga: raga, instrumentation: ["Vocal (M)"])
        let p = Piece(phrases: [phrase], raga: raga, instrumentation: [.vocalM])
        XCTAssertEqual(phrase.firstTrajIdxs(), [0, 2], "same vowel continues; a new vowel starts a label")
        let d = DisplayDescription.build(p)
        let vowels = markers(d, .vowel)
        XCTAssertEqual(vowels.map(\.text), ["kā", "i"])
        XCTAssertEqual(vowels.map(\.time), [0, 2])
        XCTAssertEqual(vowels[0].logFreq!, log2(240), accuracy: 1e-12)
        let consonants = markers(d, .consonant)
        // Both consonants get a diamond; only the ending one is labelled (its English
        // transliteration, the bare letter), the starting one lives in the vowel label "kā".
        XCTAssertEqual(consonants.map(\.text), [nil, "t"])
        XCTAssertEqual(consonants.map(\.time), [0, 3])
        XCTAssertTrue(markers(d, .pluck).isEmpty)
        XCTAssertEqual(d.trajectories.count, 3, "monophonic: one string")
    }

    func testFirstTrajIdxsTriggers() {
        let raga = Self.raga
        let sa = Self.pitch(0)
        func v(_ vowel: String, start: String? = nil, end: String? = nil) -> Trajectory {
            Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: .vocalM, vowel: vowel,
                       startConsonant: start, endConsonant: end)
        }
        let silent = Trajectory(id: 12, pitches: [], durTot: 1, fundID12: 240)
        let phrase = Phrase(trajectories: [v("a"), v("a"), silent, v("a"), v("a", start: "ka"),
                                           v("a", end: "ta"), v("a"), v("a")],
                            raga: raga, instrumentation: ["Vocal (M)"])
        // first; after silence; starting consonant; after an ending consonant.
        XCTAssertEqual(phrase.firstTrajIdxs(), [0, 3, 4, 6])
    }

    func testGlyphMarkersCarryTheirTrajectoryID() {
        let p = piece()
        let d = DisplayDescription.build(p)
        let glyphKinds: Set<DisplayDescription.Marker.Kind> = [.pluck, .dampen, .hammerOn, .hammerOff, .slide, .krintin, .sargamLabel, .bol, .vowel, .consonant]
        let ids = Set(p.phraseGrid[0].flatMap { $0.trajectoryGrid.flatMap { $0.map(\.uniqueId) } })
        for m in d.markers {
            if glyphKinds.contains(m.kind) {
                XCTAssertNotNil(m.trajectoryID, "\(m.kind) at \(m.time)")
                XCTAssertTrue(ids.contains(m.trajectoryID ?? ""), "\(m.kind) at \(m.time) points at a real trajectory")
            } else {
                XCTAssertNil(m.trajectoryID, "\(m.kind) is structural")
            }
        }
        let slide = d.markers.first { $0.kind == .slide }!
        XCTAssertEqual(slide.trajectoryID, p.phraseGrid[0][0].trajectories[2].uniqueId)
        let v = EditFixtures.vocalPiece()
        let dv = DisplayDescription.build(v)
        XCTAssertEqual(dv.markers.first { $0.kind == .vowel }?.trajectoryID, v.phraseGrid[0][0].trajectories[0].uniqueId)
        XCTAssertEqual(dv.markers.first { $0.kind == .consonant }?.trajectoryID, v.phraseGrid[0][0].trajectories[0].uniqueId)
    }

    func testSargamLinesSpanTheSpectrogramRange() {
        let lines = DisplayDescription.sargamLines(Raga(fundamental: 240))
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy { $0.logFreq >= log2(75) && $0.logFreq <= log2(2400) })
        XCTAssertTrue(lines.contains { $0.label == "S" && abs($0.logFreq - log2(240)) < 1e-9 && $0.rank == 0 })
        XCTAssertTrue(lines.contains { $0.label == "P" && $0.rank == 1 })
        XCTAssertEqual(lines, lines.sorted { $0.logFreq < $1.logFreq })
    }
}
