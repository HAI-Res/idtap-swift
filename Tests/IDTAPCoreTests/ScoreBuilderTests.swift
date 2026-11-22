import XCTest
import IDTAPScore
@testable import IDTAPCore

/// Piece → Score on a synthetic piece: segment count, silence flags, articulation times,
/// chikari strums, meter pulses, gain and vowel handling.
final class ScoreBuilderTests: XCTestCase {

    /// Sitar, one track, two phrases:
    ///   phrase 0 (3 s): fixed sa 1 s (pluck at 0), silent 1 s, bend sa→pa 1 s (pluck at 0, slide at 0.5)
    ///   phrase 1 (2 s): fixed pa 2 s (pluck at 0, dampen at 0.75); chikari at 0.5
    /// Second string: phrase 0 all silent (synthesised), phrase 1 has a sounding jor of 2 s.
    private func sitarPiece() -> Piece {
        let raga = Raga(fundamental: 240)
        let r = raga.stratifiedRatios
        let sa = Pitch(swara: 0, fundamental: 240, ratios: r)
        let pa = Pitch(swara: 4, fundamental: 240, ratios: r)
        let t0 = Trajectory(id: 0, pitches: [sa], durTot: 1)
        let t1 = Trajectory(id: 12, pitches: [], durTot: 1, fundID12: 240)
        let t2 = Trajectory(id: 1, pitches: [sa, pa], durTot: 1,
                            articulations: ["0.00": Articulation(name: "pluck"),
                                            "0.50": Articulation(name: "slide")])
        let p0 = Phrase(trajectories: [t0, t1, t2], raga: raga)
        let t3 = Trajectory(id: 0, pitches: [pa], durTot: 2,
                            articulations: ["0.00": Articulation(name: "pluck"),
                                            "0.75": Articulation(name: "dampen")])
        let jor = Trajectory(id: 0, pitches: [sa], durTot: 2)
        let p1 = Phrase(chikaris: ["0.50": Chikari(fundamental: 240)], raga: raga,
                        trajectoryGrid: [[t3], [jor]])
        let meter = Meter(hierarchy: [.segments([4, 4, 4, 4]), .count(2)], startTime: 0.5, tempo: 120, repetitions: 1)
        return Piece(phrases: [p0, p1], raga: raga, instrumentation: [.sitar], meters: [meter])
    }

    func testTrackShapeAndTiming() {
        let piece = sitarPiece()
        let score = ScoreBuilder.build(piece)
        XCTAssertEqual(score.duration, 5, accuracy: 1e-9)
        XCTAssertEqual(score.tracks.count, 1)
        let track = score.tracks[0]
        XCTAssertEqual(track.instrument, .sitar)
        XCTAssertEqual(track.instrumentationName, "Sitar")
        XCTAssertEqual(track.strings.count, 2)

        let main = track.strings[0].segments
        XCTAssertEqual(main.count, 4)
        XCTAssertEqual(main.map(\.silent), [false, true, false, false])
        XCTAssertEqual(main.map(\.start), [0, 1, 2, 3])
        XCTAssertEqual(main.map(\.duration), [1, 1, 1, 2])
        XCTAssertEqual(main.map(\.trajectoryID), [0, 12, 1, 0])
        // Segments are contiguous and sorted.
        for i in 1..<main.count { XCTAssertEqual(main[i].start, main[i - 1].end, accuracy: 1e-9) }

        let jor = track.strings[1].segments
        XCTAssertEqual(jor.map(\.silent), [true, false])
        XCTAssertEqual(jor.map(\.start), [0, 3])
        XCTAssertEqual(jor.map(\.duration), [3, 2])
    }

    func testFrequencyControlPoints() {
        let piece = sitarPiece()
        let main = ScoreBuilder.build(piece).tracks[0].strings[0].segments
        // 5 ms grid: a 1 s trajectory has 200 points, a 2 s one 400.
        XCTAssertEqual(main[0].logFreq.count, 200)
        XCTAssertEqual(main[3].logFreq.count, 400)
        XCTAssertTrue(main[1].logFreq.isEmpty)
        // Fixed sa sits at log2(240) throughout, untransposed.
        XCTAssertEqual(Double(main[0].logFreq.first!), log2(240), accuracy: 1e-5)
        XCTAssertEqual(Double(main[0].logFreq.last!), log2(240), accuracy: 1e-5)
        // The bend starts on sa and ends where the shape function ends.
        let traj = piece.phraseGrid[0][0].trajectories[2]
        XCTAssertEqual(Double(main[2].logFreq.first!), traj.compute(0, logScale: true), accuracy: 1e-5)
        XCTAssertEqual(Double(main[2].logFreq.last!), traj.compute(1, logScale: true), accuracy: 1e-5)
        XCTAssertGreaterThan(Double(main[2].logFreq.last!), Double(main[2].logFreq.first!) + 0.5)
        // Interpolation convenience agrees with compute at the midpoint.
        XCTAssertEqual(Double(main[2].logFreq(at: 2.5)!), traj.compute(0.5, logScale: true), accuracy: 1e-4)
        // A sitar segment carries no gain lane.
        XCTAssertNil(main[0].gain)
        XCTAssertNil(main[0].vowel)
    }

    func testSilenceFlags() {
        let main = ScoreBuilder.build(sitarPiece()).tracks[0].strings[0].segments
        XCTAssertTrue(main[0].fromSilence)   // first on the string
        XCTAssertTrue(main[0].toSilence)     // followed by silence
        XCTAssertTrue(main[2].fromSilence)   // preceded by silence
        XCTAssertFalse(main[2].toSilence)    // followed by a sounding trajectory
        XCTAssertFalse(main[3].fromSilence)
        XCTAssertTrue(main[3].toSilence)     // last on the string
    }

    func testArticulationsAreAbsoluteWithWebAmplitudes() {
        let main = ScoreBuilder.build(sitarPiece()).tracks[0].strings[0].segments
        // Sitar trajectories get a default pluck at 0.
        XCTAssertEqual(main[0].articulations.map(\.kind), [.pluck])
        XCTAssertEqual(main[0].articulations[0].time, 0)
        XCTAssertEqual(main[0].articulations[0].amplitude, 0.5)
        let bend = main[2].articulations
        XCTAssertEqual(bend.map(\.kind), [.pluck, .slide])
        XCTAssertEqual(bend.map(\.time), [2.0, 2.5])
        XCTAssertEqual(bend.map(\.amplitude), [0.5, 0.1])
        let last = main[3].articulations
        XCTAssertEqual(last.map(\.kind), [.pluck, .dampen])
        XCTAssertEqual(last[1].time, 3 + 0.75 * 2, accuracy: 1e-9)
        XCTAssertTrue(main[1].articulations.isEmpty)
    }

    func testChikariPart() {
        let piece = sitarPiece()
        let chikari = ScoreBuilder.build(piece).tracks[0].chikari
        XCTAssertNotNil(chikari)
        // Yaman has pa and a single ga variant: four drone strings.
        XCTAssertEqual(chikari!.frequencies.count, 4)
        XCTAssertEqual(chikari!.frequencies[0], 960, accuracy: 1e-9)   // sa, oct 2
        XCTAssertEqual(chikari!.frequencies[1], 480, accuracy: 1e-9)   // sa, oct 1
        XCTAssertEqual(chikari!.frequencies, piece.chikariFreqs)
        XCTAssertEqual(chikari!.strums.count, 1)
        XCTAssertEqual(chikari!.strums[0].time, 3.5, accuracy: 1e-9)   // phrase 1 starts at 3
        XCTAssertEqual(chikari!.strums[0].stringMask, 0b1111)
    }

    func testMeterPulsesWithVibhags() {
        let score = ScoreBuilder.build(sitarPiece())
        // 16 matras at 120 bpm from 0.5 s.
        XCTAssertEqual(score.meterPulses.count, 16)
        XCTAssertEqual(score.meterPulses.first!.time, 0.5, accuracy: 1e-9)
        XCTAssertEqual(score.meterPulses[1].time, 1.0, accuracy: 1e-9)
        let vibhags = score.meterPulses.enumerated().filter { $0.element.isVibhag }.map(\.offset)
        XCTAssertEqual(vibhags, [0, 4, 8, 12])
        XCTAssertEqual(score.meterPulses, score.meterPulses.sorted { $0.time < $1.time })
    }

    func testMeterPulsesUseTheTalaPresetWhenHierarchyIsFlat() {
        guard let m = Meter.fromTala("Tintal", startTime: 0, tempo: 60, repetitions: 2) else {
            return XCTFail("no Tintal preset")
        }
        let pulses = ScoreBuilder.meterPulses([m])
        XCTAssertEqual(pulses.count, 32)
        let vibhags = pulses.enumerated().filter { $0.element.isVibhag }.map(\.offset)
        XCTAssertEqual(vibhags, [0, 4, 8, 12, 16, 20, 24, 28])
        let flat = Meter(hierarchy: [.count(3), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        XCTAssertEqual(ScoreBuilder.meterPulses([flat]).count, 3)
        // No vibhag structure at all: every click is a matra, as in Synths.vue.
        XCTAssertTrue(ScoreBuilder.meterPulses([flat]).allSatisfy { !$0.isVibhag })
    }

    func testTuningTones() {
        let tones = ScoreBuilder.tuningTones(Raga(fundamental: 240))
        XCTAssertEqual(tones.count, 7)
        XCTAssertEqual(tones.first!.frequency, 240, accuracy: 1e-9)
        XCTAssertEqual(tones.first!.label, "S")
        XCTAssertEqual(tones.map(\.label), ["S", "R", "G", "M", "P", "D", "N"])
        XCTAssertLessThan(tones.last!.frequency, 480)
    }

    func testVocalTrackGetsGainAndVowel() {
        let raga = Raga(fundamental: 200)
        let sa = Pitch(swara: 0, fundamental: 200, ratios: raga.stratifiedRatios)
        var auto = Automation(values: [.init(normTime: 0, value: 0), .init(normTime: 1, value: 1)])
        auto.addValue(normTime: 0.5, value: 1)
        let t0 = Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: .vocalM,
                            vowel: "ā", automation: auto)
        let t1 = Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: .vocalM, vowel: "xx")
        let t2 = Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: .vocalM)
        let phrase = Phrase(trajectories: [t0, t1, t2], raga: raga, instrumentation: ["Vocal (M)"])
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.vocalM])
        let track = ScoreBuilder.build(piece).tracks[0]
        XCTAssertEqual(track.instrument, .vocalMale)
        XCTAssertEqual(track.strings.count, 1)
        XCTAssertNil(track.chikari)
        let segs = track.strings[0].segments
        XCTAssertEqual(segs.count, 3)
        XCTAssertEqual(segs[0].vowel, 1)
        XCTAssertNil(segs[1].vowel, "unknown vowels map to neutral")
        XCTAssertNil(segs[2].vowel)
        let gain = segs[0].gain
        XCTAssertNotNil(gain)
        XCTAssertEqual(gain!.count, segs[0].logFreq.count)
        XCTAssertEqual(gain!.first!, 0, accuracy: 1e-6)
        XCTAssertEqual(gain![gain!.count / 2], 1, accuracy: 0.02)
        XCTAssertEqual(gain!.last!, 1, accuracy: 1e-6)
        XCTAssertEqual(Double(gain![50]), auto.valueAtX(50.0 / 199.0), accuracy: 1e-6)
        // Unity automation (the vocal default) is elided.
        XCTAssertNil(segs[2].gain)
        // Vocal trajectories carry no default pluck.
        XCTAssertTrue(segs[0].articulations.isEmpty)
        XCTAssertTrue(segs[0].fromSilence)
        XCTAssertFalse(segs[0].toSilence)
    }

    func testVowelTableMatchesTheEngineOrder() {
        XCTAssertEqual(ScoreBuilder.vowelNames, Trajectory.vIsos)
        XCTAssertEqual(ScoreBuilder.vowelNames.count, 11)
        XCTAssertEqual(ScoreBuilder.vowelIndex("a"), 0)
        XCTAssertEqual(ScoreBuilder.vowelIndex("_"), 10)
        XCTAssertNil(ScoreBuilder.vowelIndex(nil))
    }

    /// A vocal track sings its syllable tier: each syllable's vowel holds from its anchor trajectory to the
    /// next syllable, through whatever pack the piece names.
    private func tierPiece(phonology: String?, syllables: [[String: JSONValue]]) -> (Piece, [Trajectory]) {
        let raga = Raga(fundamental: 200)
        let sa = Pitch(swara: 0, fundamental: 200, ratios: raga.stratifiedRatios)
        let trajs = (0..<5).map { i in
            i == 3 ? Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 200)
                   : Trajectory(id: 0, pitches: [sa], durTot: 0.5, instrumentation: .vocalF)
        }
        var phrase = Phrase(trajectories: trajs, raga: raga, instrumentation: ["Vocal (F)"])
        phrase.syllables = syllables.enumerated().map { k, o in
            var o = o
            o["anchor"] = .object(["traj": .string(trajs[[0, 2, 4][k]].uniqueId), "t": .number(0)])
            return Syllable(json: o)
        }
        var piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.vocalF])
        if let phonology { piece.system = TranscriptionSystem(json: .object(["phonology": .string(phonology)])) }
        return (piece, trajs)
    }

    func testVocalTrackSingsTheSyllableTierInAnyPack() {
        let idx = { (name: String) in ScoreBuilder.vowelIndex(name) }
        // Cantonese: han (ɐ), ming (i before ng is [e]), jyut (y)
        var (piece, _) = tierPiece(phonology: "jyutping", syllables: [
            ["onset": .string("h"), "nucleus": .string("a"), "coda": .string("n")],
            ["onset": .string("m"), "nucleus": .string("i"), "coda": .string("ng")],
            ["onset": .string("j"), "nucleus": .string("yu"), "coda": .string("t")]])
        var v = ScoreBuilder.build(piece).tracks[0].strings[0].segments.map(\.vowel)
        XCTAssertEqual(v, [idx("ipa:ɐ"), idx("ipa:ɐ"), idx("ipa:e"), nil, idx("ipa:y")], "a syllable holds to the next; silence has none")
        // Kurmanji: wa (ɑ), yê (e), lê
        (piece, _) = tierPiece(phonology: "kurmanji", syllables: [
            ["onset": .string("w"), "nucleus": .string("a")], ["onset": .string("y"), "nucleus": .string("ê")],
            ["onset": .string("l"), "nucleus": .string("ê")]])
        v = ScoreBuilder.build(piece).tracks[0].strings[0].segments.map(\.vowel)
        XCTAssertEqual(v, [idx("ipa:ɑ"), idx("ipa:ɑ"), idx("ipa:e"), nil, idx("ipa:e")])
        // Hindustani (no system = hindi-urdu): the pack's own vowel letters are the engine's
        (piece, _) = tierPiece(phonology: nil, syllables: [
            ["nucleus": .string("ā")], ["nucleus": .string("ī")], ["lyric": .object(["vowel": .string("ō"), "source": .string("model")])]])
        v = ScoreBuilder.build(piece).tracks[0].strings[0].segments.map(\.vowel)
        XCTAssertEqual(v, [1, 1, 3, nil, 8])
        // a syllable with no vowel leaves the trajectory's own (legacy) vowel
        (piece, _) = tierPiece(phonology: "jyutping", syllables: [["orthography": .string("·")], [:], [:]])
        XCTAssertEqual(ScoreBuilder.build(piece).tracks[0].strings[0].segments.map(\.vowel), [nil, nil, nil, nil, nil])
        XCTAssertEqual(ScoreBuilder.vowelIndex(ipa: "ŋ̍"), idx("ipa:ə"), "a syllabic nasal hums on the neutral vowel")
        XCTAssertEqual(ScoreBuilder.vowelIndex(ipa: "ɔːy̯"), idx("ipa:ɔ"), "the first vowel of a diphthong")
    }

    func testVeryShortTrajectoriesStillGetTwoPoints() {
        let raga = Raga()
        let t = Trajectory(id: 0, pitches: [Pitch()], durTot: 0.001)
        let piece = Piece(phrases: [Phrase(trajectories: [t], raga: raga)], raga: raga)
        let seg = ScoreBuilder.build(piece).tracks[0].strings[0].segments[0]
        XCTAssertEqual(seg.logFreq.count, 2)
    }

    func testOtherInstrumentationsMapToTheNearestVoice() {
        XCTAssertEqual(ScoreBuilder.voice(for: .sarod), .sitar)
        XCTAssertEqual(ScoreBuilder.voice(for: .violin), .sarangi)
        XCTAssertEqual(ScoreBuilder.voice(for: .vocalF), .vocalFemale)
        let raga = Raga()
        let piece = Piece(phrases: [Phrase(trajectories: [Trajectory(durTot: 1)], raga: raga)],
                          raga: raga, instrumentation: [.sarod])
        let track = ScoreBuilder.build(piece).tracks[0]
        XCTAssertEqual(track.instrumentationName, "Sarod")
        XCTAssertEqual(track.strings.count, 1)
    }

    func testScoreFromAContractPiece() throws {
        guard Contract.requireFixtures(self) else { return }
        for fx in try Contract.fixtures("piece") {
            let piece = Piece.fromJSON(fx.json["pieceJson"] ?? .object([:]))
            let score = ScoreBuilder.build(piece)
            XCTAssertEqual(score.duration, piece.durTot ?? -1, fx.name)
            XCTAssertEqual(score.tracks.count, piece.instrumentation.count, fx.name)
            for track in score.tracks {
                for string in track.strings {
                    var cursor = 0.0
                    for seg in string.segments {
                        XCTAssertEqual(seg.start, cursor, accuracy: 1e-9, fx.name)
                        cursor += seg.duration
                        if !seg.silent { XCTAssertGreaterThanOrEqual(seg.logFreq.count, 2, fx.name) }
                    }
                    XCTAssertEqual(cursor, score.duration, accuracy: 1e-6, "\(fx.name) string spans the piece")
                }
            }
        }
    }
}
