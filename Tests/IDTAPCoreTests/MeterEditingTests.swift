import XCTest
@testable import IDTAPCore

/// Meter editing against meter.ts semantics; assertions ported from meter.test.ts where they
/// exist, plus one test per operation and a wire round trip after each.
final class MeterEditingTests: XCTestCase {

    private func tintal(_ reps: Int = 1) -> Meter { Meter.fromTala("Tintal", startTime: 0, tempo: 60, repetitions: reps)! }
    private func jhoomra() -> Meter { Meter.fromTala("Jhoomra", startTime: 0, tempo: 60, repetitions: 1)! }
    private func matraTimes(_ m: Meter) -> [Double] { m.getMatraPulses().map(\.realTime) }

    /// A meter must survive the wire with every pulse time and layer intact, and its copies of
    /// shared pulses must agree.
    private func assertConsistent(_ m: Meter, file: StaticString = #filePath, line: UInt = #line) {
        let again = Meter.fromJSON(m.toJSON())
        let ja = m.toJSON().serialized(), jb = again.toJSON().serialized()
        if ja != jb, let dir = ProcessInfo.processInfo.environment["IDTAP_DUMP_DIR"] {
            try? ja.write(toFile: dir + "/meter-a.json", atomically: true, encoding: .utf8)
            try? jb.write(toFile: dir + "/meter-b.json", atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(again.realTimes.count, m.realTimes.count, file: file, line: line)
        for (a, b) in zip(again.realTimes, m.realTimes) { XCTAssertEqual(a, b, accuracy: 1e-9, file: file, line: line) }
        XCTAssertEqual(again.allPulses.map(\.lowestLayer), m.allPulses.map(\.lowestLayer), file: file, line: line)
        XCTAssertEqual(again.toJSON().serialized(), m.toJSON().serialized(), "byte-stable", file: file, line: line)
        var seen: [String: Double] = [:]
        for ps in m.allPulseStructures {
            for p in ps.pulses {
                if let t = seen[p.uniqueId] { XCTAssertEqual(t, p.realTime, accuracy: 1e-12, "shared pulse copies agree", file: file, line: line) }
                seen[p.uniqueId] = p.realTime
            }
        }
    }

    // MARK: Segment helpers (meter.test.ts 6-97)

    func testSegmentBoundaries() {
        XCTAssertEqual(tintal().getSegmentBoundaryIndices(), [0, 4, 8, 12])
        XCTAssertEqual(jhoomra().getSegmentBoundaryIndices(), [0, 3, 7, 10])
        XCTAssertEqual(tintal(2).getSegmentBoundaryIndices(), [0, 4, 8, 12, 16, 20, 24, 28])
        XCTAssertEqual(Meter(hierarchy: [.count(4), .count(4)]).getSegmentBoundaryIndices(), [])
        XCTAssertEqual(tintal().getMatraPulses().count, 16)
        let m = tintal(), mp = m.getMatraPulses()
        XCTAssertEqual([0, 4, 8, 12, 1, 5, 15].map { m.isSegmentBoundary(mp[$0].uniqueId) }, [true, true, true, true, false, false, false])
        XCTAssertTrue(m.getSegmentForMatraIndex(3)! == (0, 4))
        XCTAssertTrue(m.getSegmentForMatraIndex(7)! == (4, 8))
        XCTAssertTrue(m.getSegmentForMatraIndex(15)! == (12, 16))
        let j = jhoomra()
        XCTAssertTrue(j.getSegmentForMatraIndex(6)! == (3, 7))
        XCTAssertTrue(j.getSegmentForMatraIndex(10)! == (10, 14))
    }

    // MARK: offsetSegmentBoundary (meter.test.ts 98-251)

    func testOffsetSegmentBoundaryRespacesBothSegments() throws {
        var m = tintal()
        let mp = m.getMatraPulses()
        let nextBoundaryTime = mp[8].realTime
        XCTAssertTrue(try m.offsetSegmentBoundary(mp[4].uniqueId, 0.5))
        let t = matraTimes(m)
        XCTAssertEqual(t[4], 4.5, accuracy: 1e-3)
        XCTAssertEqual(t[8], nextBoundaryTime, accuracy: 1e-3)
        XCTAssertEqual(t[0], 0, accuracy: 1e-3); XCTAssertEqual(t[1], 1.125, accuracy: 1e-3)
        XCTAssertEqual(t[2], 2.25, accuracy: 1e-3); XCTAssertEqual(t[3], 3.375, accuracy: 1e-3)
        XCTAssertEqual(t[5], 5.375, accuracy: 1e-3); XCTAssertEqual(t[6], 6.25, accuracy: 1e-3); XCTAssertEqual(t[7], 7.125, accuracy: 1e-3)
        assertConsistent(m)
    }

    func testOffsetSegmentBoundaryResetsManualAdjustments() throws {
        var m = tintal()
        let mp = m.getMatraPulses()
        try m.offsetPulseDirect(mp[5].uniqueId, 0.3)
        XCTAssertEqual(matraTimes(m)[5], 5.3, accuracy: 1e-3)
        try m.offsetSegmentBoundary(mp[4].uniqueId, 0.5)
        XCTAssertEqual(matraTimes(m)[5], 5.375, accuracy: 1e-3)
        assertConsistent(m)
    }

    func testOffsetSegmentBoundaryRefusals() throws {
        var m = tintal()
        let mp = m.getMatraPulses()
        XCTAssertFalse(try m.offsetSegmentBoundary(mp[0].uniqueId, 0.5))
        XCTAssertFalse(try m.offsetSegmentBoundary(mp[5].uniqueId, 0.5))
        var flat = Meter(hierarchy: [.count(4), .count(4)])
        XCTAssertFalse(try flat.offsetSegmentBoundary(flat.getMatraPulses()[0].uniqueId, 0.5))
    }

    func testOffsetSegmentBoundaryJhoomra() throws {
        var m = jhoomra()
        let mp = m.getMatraPulses()
        let next = mp[7].realTime
        XCTAssertTrue(try m.offsetSegmentBoundary(mp[3].uniqueId, 0.25))
        let t = matraTimes(m)
        XCTAssertEqual(t[3], 3.25, accuracy: 1e-3)
        XCTAssertEqual(t[7], next, accuracy: 1e-3)
        let prevSpacing = 3.25 / 3, nextSpacing = 3.75 / 4
        XCTAssertEqual(t[1], prevSpacing, accuracy: 1e-3); XCTAssertEqual(t[2], prevSpacing * 2, accuracy: 1e-3)
        XCTAssertEqual(t[4], 3.25 + nextSpacing, accuracy: 1e-3); XCTAssertEqual(t[6], 3.25 + nextSpacing * 3, accuracy: 1e-3)
        assertConsistent(m)
    }

    // MARK: offsetPulse + serialization (meter.test.ts 252-360)

    func testOffsetPulsePreservedThroughSerialization() throws {
        var m = Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1)
        XCTAssertEqual(m.realTimes, [0, 1, 2, 3])
        try m.offsetPulse(m.allPulses[2].uniqueId, by: -0.25)
        XCTAssertEqual(m.realTimes[2], 1.75, accuracy: 1e-5)
        assertConsistent(m)
        var two = Meter(hierarchy: [.count(4), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        try two.offsetPulse(two.allPulses[4].uniqueId, by: 0.1)
        XCTAssertEqual(two.realTimes[4], 2.1, accuracy: 1e-9)
        XCTAssertEqual(two.realTimes.count, 8)
        assertConsistent(two)
        var multi = Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1)
        try multi.offsetPulse(multi.allPulses[1].uniqueId, by: 0.1)
        try multi.offsetPulse(multi.allPulses[2].uniqueId, by: -0.15)
        try multi.offsetPulse(multi.allPulses[3].uniqueId, by: 0.05)
        XCTAssertEqual(multi.realTimes.map { ($0 * 1e9).rounded() / 1e9 }, [0, 1.1, 1.85, 3.05])
        assertConsistent(multi)
        // Beyond half a pulse without override is refused.
        XCTAssertThrowsError(try multi.offsetPulse(multi.allPulses[1].uniqueId, by: 0.6))
    }

    func testOffsettingAMatraMovesItsSubdivisions() throws {
        var m = Meter(hierarchy: [.count(4), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        // Matra 2 (at 2 s) heads the subdivision [2, 2.5]; moving it to 2.2 rebuilds children.
        let matra2 = m.getMatraPulses()[2].uniqueId
        try m.offsetPulse(matra2, by: 0.2)
        let t = m.realTimes.map { ($0 * 1e9).rounded() / 1e9 }
        XCTAssertEqual(t[4], 2.2)
        XCTAssertEqual(t[3], 1.6, "the previous matra's subdivision is re-centred")
        XCTAssertEqual(t[5], 2.6, "the moved matra's subdivision follows")
        XCTAssertEqual(m.getMatraPulses().map(\.realTime), [0, 1, 2.2, 3])
        assertConsistent(m)
    }

    // MARK: addTimePoints (meter.test.ts 505-560)

    func testAddTimePointsMultiCycle() throws {
        var m = tintal()
        XCTAssertEqual(m.getMatraPulses().count, 16)
        try m.addTimePoints((0...32).map { 16 + Double($0) }, layer: 0)
        XCTAssertEqual(m.getMatraPulses().count, 48)
        XCTAssertEqual(m.repetitions, 3)
        assertConsistent(m)
    }

    func testAddTimePointsRedistributesTheLastSegment() throws {
        var m = tintal()
        try m.addTimePoints([17], layer: 0)
        let t = matraTimes(m)
        XCTAssertEqual(t[12], 12, accuracy: 1e-3); XCTAssertEqual(t[13], 13.25, accuracy: 1e-3)
        XCTAssertEqual(t[14], 14.5, accuracy: 1e-3); XCTAssertEqual(t[15], 15.75, accuracy: 1e-3)
        assertConsistent(m)
        var n = tintal()
        try n.addTimePoints([17.5, 18.5, 19.5, 20.5, 21.5], layer: 0)
        let u = matraTimes(n)
        XCTAssertEqual(u[13], 13.375, accuracy: 1e-2); XCTAssertEqual(u[14], 14.75, accuracy: 1e-2); XCTAssertEqual(u[15], 16.125, accuracy: 1e-2)
        XCTAssertThrowsError(try n.addTimePoints([3], layer: 0), "must be after the last pulse")
        assertConsistent(n)
    }

    // MARK: fromTimePoints

    func testFromTimePointsLandsOnTheTaps() throws {
        let taps: [Double] = [1.0, 1.9, 3.1, 4.0, 5.0]
        let m = try Meter.fromTimePoints(taps, hierarchy: [.count(4)])
        XCTAssertEqual(m.startTime, 1.0)
        XCTAssertEqual(m.repetitions, 1)
        XCTAssertEqual(m.tempo, 60, accuracy: 1e-9)
        for (a, b) in zip(m.realTimes, taps.prefix(4)) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        assertConsistent(m)
        // A tala from vibhag taps: four taps for Tintal's four vibhags plus the end.
        let t = try Meter.fromTimePoints([0, 4, 8, 12, 16], hierarchy: [.segments([4, 4, 4, 4]), .count(4)], talaName: "Tintal")
        XCTAssertEqual(t.getMatraPulses().count, 16)
        XCTAssertEqual(t.getMatraPulses().map(\.realTime), (0..<16).map(Double.init))
        XCTAssertEqual(t.vibhaga.count, 4)
        assertConsistent(t)
        XCTAssertThrowsError(try Meter.fromTimePoints([1], hierarchy: [.count(4)]))
    }

    // MARK: grow / shrink

    func testGrowAndShrinkCycles() throws {
        var m = tintal()
        try m.growCycle()
        XCTAssertEqual(m.repetitions, 2)
        XCTAssertEqual(m.getMatraPulses().count, 32)
        XCTAssertEqual(m.realTimes.count, 128)
        XCTAssertEqual(m.getMatraPulses()[16].realTime, 16, accuracy: 1e-9)
        XCTAssertEqual(m.relCorpLims, [0, 32])
        assertConsistent(m)
        try m.shrinkCycle()
        XCTAssertEqual(m.repetitions, 1)
        XCTAssertEqual(m.realTimes.count, 64)
        XCTAssertEqual(m.relCorpLims, [0, 16])
        XCTAssertThrowsError(try m.shrinkCycle())
        assertConsistent(m)
    }

    func testGrowShrinkAlterLayers() throws {
        var m = Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1)
        m.growLayer(.count(3))
        XCTAssertEqual(m.hierarchy, [.count(4), .count(3)])
        let expectedThirds: [Double] = (0..<12).map { Double($0) / 3.0 }
        for (a, b) in zip(m.realTimes, expectedThirds) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(m.realTimes.count, 12)
        XCTAssertEqual(m.getMatraPulses().count, 4, "the matras keep layer 0")
        assertConsistent(m)
        try m.alterLayer(1, .count(2))
        XCTAssertEqual(m.hierarchy, [.count(4), .count(2)])
        XCTAssertEqual(m.realTimes, [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5])
        assertConsistent(m)
        try m.shrinkLayer()
        XCTAssertEqual(m.hierarchy, [.count(4)])
        XCTAssertEqual(m.realTimes, [0, 1, 2, 3])
        XCTAssertTrue(m.allPulses.allSatisfy { $0.affiliations.allSatisfy { $0.layer == 0 } })
        XCTAssertThrowsError(try m.shrinkLayer())
        XCTAssertThrowsError(try m.alterLayer(3, .count(2)))
        assertConsistent(m)
        // A segmented deeper layer.
        m.growLayer(.segments([1, 2]))
        XCTAssertEqual(m.realTimes.count, 12)
        assertConsistent(m)
    }

    // MARK: tempo and start

    func testAdjustTempoAndStartTime() throws {
        var m = tintal()
        try m.adjustTempo(120)
        XCTAssertEqual(m.tempo, 120)
        XCTAssertEqual(m.durTot, 8, accuracy: 1e-9)
        XCTAssertEqual(m.getMatraPulses().map(\.realTime), (0..<16).map { Double($0) * 0.5 })
        XCTAssertEqual(m.relCorpLims[1], 8, accuracy: 1e-9)
        assertConsistent(m)
        try m.setStartTime(10)
        XCTAssertEqual(m.startTime, 10)
        XCTAssertEqual(m.realTimes.first!, 10, accuracy: 1e-9)
        XCTAssertEqual(m.getMatraPulses()[15].realTime, 17.5, accuracy: 1e-9)
        try m.adjustStartTime(-2)
        XCTAssertEqual(m.startTime, 8)
        XCTAssertThrowsError(try m.adjustStartTime(-9))
        assertConsistent(m)
        // An offset pulse keeps its proportional place through a tempo change.
        var o = Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1)
        try o.offsetPulse(o.allPulses[2].uniqueId, by: 0.25)
        try o.adjustTempo(120)
        XCTAssertEqual(o.realTimes.map { ($0 * 1e9).rounded() / 1e9 }, [0, 0.5, 1.125, 1.5])
        assertConsistent(o)
    }

    func testResetTempoReexpressesWithoutMovingPulses() throws {
        var m = Meter(hierarchy: [.count(4), .count(2)], startTime: 0, tempo: 60, repetitions: 1)
        try m.offsetPulse(m.getMatraPulses()[3].uniqueId, by: 0.4)   // last matra to 3.4
        let before = m.realTimes
        try m.resetTempo()
        for (a, b) in zip(m.realTimes, before) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        // The last pulse (3.4 + its subdivision at 3.9?) sets the new tempo.
        XCTAssertNotEqual(m.tempo, 60)
        XCTAssertEqual(m.pulseStructures[0][0].tempo, m.tempo, accuracy: 1e-9)
        assertConsistent(m)
    }

    func testTrimEndTime() throws {
        var m = tintal()
        // Hide the last vibhag and trim: the meter should end one vibhag after matra 8.
        try m.hidePulseAndFollowing(m.getMatraPulses()[12].uniqueId)
        XCTAssertEqual(m.allCorporealPulses.count, 48)
        try m.trimEndTime(anchor: .vibhag)
        // The visible vibhags (0, 4, 8) are 4 s apart, so the meter ends at 12 and the matras
        // after the last visible boundary — hidden ones included, as in meter.ts — are squeezed
        // evenly into that last vibhag.
        XCTAssertEqual(m.durTot, 12, accuracy: 1e-6)
        let matras = m.getMatraPulses().map(\.realTime)
        XCTAssertEqual(matras.map { ($0 * 1e6).rounded() / 1e6 }, (0..<9).map(Double.init) + [8.5, 9, 9.5, 10, 10.5, 11, 11.5])
        XCTAssertEqual(m.tempo, 80, accuracy: 1e-6)
        assertConsistent(m)
        // Matra anchor: the visible matras 0…11 are 1 s apart, so the meter ends at 12.
        var n = tintal()
        try n.hidePulseAndFollowing(n.getMatraPulses()[12].uniqueId)
        try n.trimEndTime(anchor: .matra)
        XCTAssertEqual(n.durTot, 12, accuracy: 1e-6)
        assertConsistent(n)
    }

    // MARK: corporeal range

    func testHideAndShow() throws {
        var m = tintal()
        let mp = m.getMatraPulses()
        try m.hidePulseAndPriors(mp[4].uniqueId)
        XCTAssertEqual(m.allCorporealPulses.first!.realTime, 4.25, accuracy: 1e-9, "the pulse itself is hidden")
        try m.hidePulseAndFollowing(mp[12].uniqueId)
        XCTAssertEqual(m.allCorporealPulses.last!.realTime, 11.75, accuracy: 1e-9)
        XCTAssertEqual(m.propCorpLims[0], 0.25, accuracy: 1e-9)
        XCTAssertEqual(m.propCorpLims[1], 0.75, accuracy: 1e-9)
        assertConsistent(m)
        try m.showPriorPulses()
        XCTAssertEqual(m.allCorporealPulses.first!.realTime, 0)
        try m.showLaterPulses()
        XCTAssertEqual(m.allCorporealPulses.count, 64)
        XCTAssertThrowsError(try m.limitPropCorporeality(propStartTime: 0.8, propEndTime: 0.5))
        assertConsistent(m)
    }

    // MARK: musical time

    func testGetMusicalTime() throws {
        let m = tintal(2)
        XCTAssertNil(try m.getMusicalTime(-1))
        XCTAssertNil(try m.getMusicalTime(32))
        let a = try m.getMusicalTime(5.5)!
        XCTAssertEqual(a.cycleNumber, 0)
        XCTAssertEqual(a.hierarchicalPosition, [5, 2])
        XCTAssertEqual(a.fractionalBeat, 0, accuracy: 1e-9)
        let b = try m.getMusicalTime(21.125)!
        XCTAssertEqual(b.cycleNumber, 1)
        XCTAssertEqual(b.hierarchicalPosition, [5, 0])
        XCTAssertEqual(b.fractionalBeat, 0.5, accuracy: 1e-9)
        let c = try m.getMusicalTime(21.125, referenceLevel: 0)!
        XCTAssertEqual(c.hierarchicalPosition, [5])
        XCTAssertEqual(c.fractionalBeat, 0.125, accuracy: 1e-9)
        XCTAssertThrowsError(try m.getMusicalTime(1, referenceLevel: 5))
        XCTAssertEqual(m.pulseIndexToHierarchicalPosition(23), [5, 3])
        XCTAssertEqual(m.hierarchicalPositionToPulseIndex([5, 3], cycle: 1), 64 + 23)
    }

    // MARK: piece

    func testPieceMetersAndMagnet() throws {
        var p = EditFixtures.sitarPiece()
        let a = Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1)      // 0-4
        try p.addMeter(a)
        XCTAssertThrowsError(try p.addMeter(Meter(hierarchy: [.count(4)], startTime: 2, tempo: 60, repetitions: 1)))
        let b = Meter(hierarchy: [.count(2)], startTime: 4.5, tempo: 120, repetitions: 1)   // 4.5-5.5
        try p.addMeter(b)
        XCTAssertEqual(p.meters.count, 2)
        XCTAssertEqual(p.meterMagnetize(1.3), 1)
        XCTAssertEqual(p.meterMagnetize(4.2), 4.2, "outside every visible range")
        XCTAssertEqual(p.meterMagnetize(4.8), 5.0)
        XCTAssertEqual(p.adjacentMeterPulse(1.3, .right), 2)
        XCTAssertEqual(p.adjacentMeterPulse(1.3, .left), 1)
        XCTAssertEqual(p.adjacentMeterPulse(0, .left), nil)
        XCTAssertEqual(p.adjacentMeterPulse(3.0, .right), nil, "no visible pulse after the last within the range")
        var edited = a
        try edited.adjustTempo(120)
        try p.updateMeter(edited)
        XCTAssertEqual(p.meters[0].tempo, 120)
        try p.removeMeter(id: a.uniqueId)
        XCTAssertEqual(p.meters.map(\.uniqueId), [b.uniqueId])
        XCTAssertThrowsError(try p.removeMeter(id: a.uniqueId))
        assertSettled(p)
    }
}
