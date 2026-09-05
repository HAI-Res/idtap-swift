import XCTest
@testable import IDTAPCore

/// Piece: the healing loader, string synchronisation, and the ported assertions from
/// `piece.test.ts` and `stringSyncDuration.test.ts`.
final class PieceTests: XCTestCase {

    private func silent(_ durTot: Double) -> Trajectory {
        Trajectory(id: 12, pitches: [Pitch()], durTot: durTot)
    }
    private func sounding(_ durTot: Double) -> Trajectory {
        Trajectory(id: 0, pitches: [Pitch(), Pitch()], durTot: durTot)
    }
    private func sum(_ trajs: [Trajectory]) -> Double { trajs.reduce(0) { $0 + $1.durTot } }

    // MARK: stringSyncDuration.test.ts

    func testPhraseDurTotComesFromTheMainString() {
        let phrase = Phrase(trajectoryGrid: [[silent(10)], [silent(4), sounding(2), silent(10)]])
        XCTAssertEqual(phrase.durTot ?? -1, 10, accuracy: 1e-10)
    }

    func testPhraseDurTotFallsBackToLongestSecondaryStringWhenMainIsEmpty() {
        var phrase = Phrase(trajectoryGrid: [[], [silent(3), sounding(2)]])
        phrase.durTotFromTrajectories()
        XCTAssertEqual(phrase.durTot ?? -1, 5, accuracy: 1e-10)
    }

    func testEnsureStringSynchronizationTrimsTrailingSecondStringSilence() {
        let raga = Raga(fundamental: 240)
        let phrase = Phrase(trajectoryGrid: [[silent(10)], [silent(4), sounding(2), silent(10)]])
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sarangi])
        let s2 = piece.phraseGrid[0][0].trajectoryGrid[1]
        XCTAssertEqual(sum(s2), 10, accuracy: 1e-6)
        XCTAssertTrue(s2.contains { $0.id == 0 && abs($0.durTot - 2) < 1e-9 })
        XCTAssertEqual(piece.durTot ?? -1, 10, accuracy: 1e-6)
    }

    func testEnsureStringSynchronizationPadsAShortSecondStringWithSilence() {
        let raga = Raga(fundamental: 240)
        let phrase = Phrase(trajectoryGrid: [[silent(10)], [silent(2), sounding(3)]])
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sarangi])
        let s2 = piece.phraseGrid[0][0].trajectoryGrid[1]
        XCTAssertEqual(sum(s2), 10, accuracy: 1e-6)
        XCTAssertEqual(s2.last?.id, 12)
    }

    func testSoundingOverhangIsPreservedNotDestroyed() {
        let raga = Raga(fundamental: 240)
        let phrase = Phrase(trajectoryGrid: [[silent(10)], [silent(2), sounding(14)]])
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sarangi])
        let s2 = piece.phraseGrid[0][0].trajectoryGrid[1]
        XCTAssertTrue(s2.contains { $0.id == 0 && abs($0.durTot - 14) < 1e-9 })
        XCTAssertEqual(piece.phraseGrid[0][0].durTot ?? -1, 10, accuracy: 1e-10)
        XCTAssertEqual(piece.durTot ?? -1, 10, accuracy: 1e-6)
    }

    func testHealthyDualStringPhrasesAreUntouched() {
        let raga = Raga(fundamental: 240)
        let phrase = Phrase(trajectoryGrid: [[silent(4), sounding(6)], [silent(1), sounding(2), silent(7)]])
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sarangi])
        let s2 = piece.phraseGrid[0][0].trajectoryGrid[1]
        XCTAssertEqual(s2.count, 3)
        XCTAssertEqual(sum(s2), 10, accuracy: 1e-10)
        XCTAssertEqual(piece.durTot ?? -1, 10, accuracy: 1e-10)
    }

    func testEnsureStringSynchronizationIsIdempotentAndKeepsUniqueIds() {
        let raga = Raga(fundamental: 240)
        let phrase = Phrase(trajectories: [sounding(3)], raga: raga)
        var piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sitar])
        let firstIds = piece.phraseGrid[0][0].trajectoryGrid[1].map(\.uniqueId)
        XCTAssertEqual(firstIds.count, 1)
        piece.ensureStringSynchronization()
        XCTAssertEqual(piece.phraseGrid[0][0].trajectoryGrid[1].map(\.uniqueId), firstIds)
        // …and through the wire.
        let reloaded = Piece.fromJSON(piece.toJSON())
        XCTAssertEqual(reloaded.phraseGrid[0][0].trajectoryGrid[1].map(\.uniqueId), firstIds)
        XCTAssertEqual(reloaded.toJSON().serialized(), piece.toJSON().serialized())
    }

    func testMonophonicInstrumentsGetNoSecondString() {
        let piece = Piece(phrases: [Phrase(trajectories: [sounding(1)], instrumentation: ["Vocal (M)"])],
                          instrumentation: [.vocalM])
        XCTAssertTrue(piece.phraseGrid[0][0].trajectoryGrid.count < 2 ||
                      piece.phraseGrid[0][0].trajectoryGrid[1].isEmpty)
    }

    // MARK: piece.test.ts

    func testSerializationReconnectsGroupsAndFixesSlideAtStart() {
        let raga = Raga()
        let t1 = Trajectory(pitches: [Pitch()], durTot: 0.5,
                            articulations: ["0.00": Articulation(name: "slide")], num: 0)
        let t2 = Trajectory(pitches: [Pitch()], durTot: 0.5, num: 1)
        var phrase = Phrase(trajectories: [t1, t2], raga: raga)
        phrase.groupsGrid[0].append(Group(trajectoryUniqueIds: [t1.uniqueId, t2.uniqueId],
                                          trajectoryNums: [0, 1]))
        let piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.sitar])
        let clone = Piece.fromJSON(piece.toJSON())
        let g = clone.phrases[0].groupsGrid[0][0]
        XCTAssertEqual(g.trajectoryUniqueIds, [clone.phrases[0].trajectoryGrid[0][0].uniqueId,
                                               clone.phrases[0].trajectoryGrid[0][1].uniqueId])
        XCTAssertEqual(clone.phrases[0].trajectoryGrid[0][0].groupId, g.id)
        XCTAssertEqual(clone.phrases[0].trajectoryGrid[0][0].articulations["0.00"]?.name, "pluck")
    }

    func testMigrationFromOldSectionStartsGrid() {
        let raga = Raga()
        let ps = (0..<3).map { _ in Phrase(trajectories: [Trajectory(durTot: 1)], raga: raga) }
        var json = Piece(phrases: ps, raga: raga).toJSON().objectValue!
        // Strip the new-format flags and put the old grid back.
        json["phraseGrid"] = .array(json["phraseGrid"]!.arrayValue!.map { row in
            .array(row.arrayValue!.map { p in
                var o = p.objectValue!; o.removeValue(forKey: "isSectionStart"); return .object(o)
            })
        })
        json["sectionStartsGrid"] = .array([.array([.number(0), .number(2)])])
        let piece = Piece.fromJSON(.object(json))
        XCTAssertEqual(piece.phraseGrid[0].map(\.isSectionStart), [true, false, true])
        XCTAssertEqual(piece.sectionStarts, [0, 2])
        XCTAssertNil(piece.toJSON()["sectionStartsGrid"])
    }

    func testLegacyPhrasesKeyBecomesPhraseGrid() {
        let raga = Raga()
        let p = Phrase(trajectories: [Trajectory(durTot: 2)], raga: raga)
        var json = Piece(phrases: [p], raga: raga).toJSON().objectValue!
        let rows = json.removeValue(forKey: "phraseGrid")!.arrayValue!
        json["phrases"] = rows[0]
        json["instrumentation"] = .array([.string("Sitar"), .string("Vocal (M)")])
        let piece = Piece.fromJSON(.object(json))
        XCTAssertEqual(piece.phraseGrid.count, 2)
        XCTAssertEqual(piece.phraseGrid[0].count, 1)
        // The empty second track is padded with silence to the first track's length.
        XCTAssertEqual(piece.phraseGrid[1].count, 1)
        XCTAssertEqual(piece.phraseGrid[1][0].trajectories.first?.id, 12)
        XCTAssertEqual(piece.phraseGrid[1][0].durTot ?? -1, 2, accuracy: 1e-9)
        XCTAssertEqual(piece.durTot ?? -1, 2, accuracy: 1e-9)
    }

    func testDurTotFromPhrasesCreatesSilentPhraseForEmptyTrack() {
        let raga = Raga()
        var piece = Piece(raga: raga, instrumentation: [.sitar, .vocalM])
        piece.phraseGrid[0] = [Phrase(trajectories: [Trajectory(durTot: 1)], raga: raga)]
        piece.durTotFromPhrases()
        XCTAssertEqual(piece.phraseGrid[1].count, 1)
        XCTAssertEqual(piece.phraseGrid[1][0].trajectories[0].id, 12)
        XCTAssertEqual(piece.phraseGrid[1][0].trajectories[0].durTot, 1, accuracy: 1e-9)
    }

    func testDurArrayFromPhrasesRemovesNaNTrajectories() {
        let raga = Raga()
        var piece = Piece(raga: raga, instrumentation: [.sitar])
        var phrase = Phrase(trajectories: [Trajectory(durTot: 1), Trajectory(durTot: .nan)], raga: raga)
        phrase.durTotFromTrajectories()
        XCTAssertTrue((phrase.durTot ?? 0).isNaN)
        piece.phraseGrid[0].append(phrase)
        piece.durArrayFromPhrases()
        XCTAssertEqual(piece.phraseGrid[0][0].trajectories.count, 1)
        XCTAssertEqual(piece.phraseGrid[0][0].durTot ?? -1, 1, accuracy: 1e-9)
    }

    func testOptionalFieldsPersistThroughSerialization() {
        let created = WireDate.parse(string: "2020-01-01T00:00:00.000Z")!
        let modified = WireDate.parse(string: "2020-01-02T00:00:00.000Z")!
        let piece = Piece(phrases: [], raga: Raga(), title: "my title", dateCreated: created,
                          dateModified: modified, location: "home", id: "id1", audioID: "a1",
                          audioDBID: "db1", userID: "u1", name: "name", familyName: "fam",
                          givenName: "giv", permissions: "perm", instrumentation: [.sitar],
                          explicitPermissions: ExplicitPermissions(edit: ["e"], view: ["v"], publicView: false),
                          soloist: "solo", soloInstrument: "sitar")
        let copy = Piece.fromJSON(piece.toJSON())
        XCTAssertEqual(copy.title, "my title")
        XCTAssertEqual(copy.dateCreated, created)
        XCTAssertEqual(copy.dateModified, modified)
        XCTAssertEqual(copy.location, "home")
        XCTAssertEqual(copy.id, "id1")
        XCTAssertEqual(copy.audioID, "a1")
        XCTAssertNil(copy.audioDBID, "audio_DB_ID is not written to the wire")
        XCTAssertEqual(copy.userID, "u1")
        XCTAssertEqual(copy.name, "name")
        XCTAssertEqual(copy.familyName, "fam")
        XCTAssertEqual(copy.givenName, "giv")
        XCTAssertEqual(copy.permissions, "perm")
        XCTAssertEqual(copy.explicitPermissions, ExplicitPermissions(edit: ["e"], view: ["v"], publicView: false))
        XCTAssertEqual(copy.soloist, "solo")
        XCTAssertEqual(copy.soloInstrument, "sitar")
        XCTAssertEqual(piece.toJSON()["dateCreated"]?.stringValue, "2020-01-01T00:00:00.000Z")
    }

    func testLegacyDateAndObjectIdForms() {
        var json = Piece(phrases: [], raga: Raga()).toJSON().objectValue!
        json["dateCreated"] = .object(["$date": .string("2019-05-05T10:00:00.000Z")])
        json["_id"] = .object(["$oid": .string("5cced0a0a0a0a0a0a0a0a0a0")])
        let piece = Piece.fromJSON(.object(json))
        XCTAssertEqual(piece.id, "5cced0a0a0a0a0a0a0a0a0a0")
        XCTAssertEqual(piece.toJSON()["dateCreated"]?.stringValue, "2019-05-05T10:00:00.000Z")
        XCTAssertEqual(piece.toJSON()["_id"]?.stringValue, "5cced0a0a0a0a0a0a0a0a0a0")
    }

    func testCleanUpSectionCategorizationFillsDefaults() {
        var c = Piece.initSecCategorization().objectValue!
        c.removeValue(forKey: "Improvisation")
        c.removeValue(forKey: "Other")
        c.removeValue(forKey: "Top Level")
        let cleaned = Piece.cleanUpSectionCategorization(.object(c))
        XCTAssertNotNil(cleaned["Improvisation"])
        XCTAssertNotNil(cleaned["Other"])
        XCTAssertEqual(cleaned["Top Level"]?.stringValue, "None")
    }

    func testCompSectionTempoFallbackReplacesOldField() {
        var c = Piece.initSecCategorization().objectValue!
        c.removeValue(forKey: "Comp.-section/Tempo")
        c["Composition-section/Tempo"] = .object(["Madhya": .bool(true)])
        c.removeValue(forKey: "Top Level")
        let cleaned = Piece.cleanUpSectionCategorization(.object(c))
        XCTAssertEqual(cleaned["Comp.-section/Tempo"]?["Madhya"]?.boolValue, true)
        XCTAssertNil(cleaned["Composition-section/Tempo"])
        XCTAssertEqual(cleaned["Top Level"]?.stringValue, "Composition")
    }

    func testTopLevelInference() {
        func topLevel(_ modify: (inout [String: JSONValue]) -> Void) -> String? {
            var c = Piece.initSecCategorization().objectValue!
            c.removeValue(forKey: "Top Level")
            modify(&c)
            return Piece.cleanUpSectionCategorization(.object(c))["Top Level"]?.stringValue
        }
        XCTAssertEqual(topLevel { $0["Pre-Chiz Alap"] = .object(["Pre-Chiz Alap": .bool(true)]) }, "Pre-Chiz Alap")
        XCTAssertEqual(topLevel { $0["Alap"] = .object(["Alap": .bool(false), "Jor": .bool(true)]) }, "Alap")
        XCTAssertEqual(topLevel { $0["Tala"] = .object(["Tintal": .bool(true)]) }, "Composition")
        XCTAssertEqual(topLevel { $0["Improvisation"] = .object(["Improvisation": .bool(true)]) }, "Improvisation")
        XCTAssertEqual(topLevel { $0["Other"] = .object(["Other": .bool(true)]) }, "Other")
        XCTAssertEqual(topLevel { _ in }, "None")
    }

    func testSectionCatGridExpandsWhenFewerCategoriesThanSectionStarts() {
        let raga = Raga()
        var p1 = Phrase(trajectories: [Trajectory(durTot: 1)], raga: raga)
        var p2 = Phrase(trajectories: [Trajectory(durTot: 1)], raga: raga)
        p1.isSectionStart = true
        p2.isSectionStart = true
        let piece = Piece(phrases: [p1, p2], raga: raga, sectionCatGrid: [[]])
        XCTAssertEqual(piece.sectionStarts, [0, 1])
        XCTAssertEqual(piece.sectionCatGrid[0].count, 2)
    }

    func testAllPitchesRemovesSequentialDuplicatesWhenRepetitionIsFalse() {
        let raga = Raga()
        let t1 = Trajectory(id: 0, pitches: [Pitch(swara: 0)], durTot: 1)
        let t2 = Trajectory(id: 0, pitches: [Pitch(swara: 0)], durTot: 1)
        let t3 = Trajectory(id: 0, pitches: [Pitch(swara: 2)], durTot: 1)
        let piece = Piece(phrases: [Phrase(trajectories: [t1, t2, t3], raga: raga)], raga: raga)
        XCTAssertEqual(piece.allPitches().count, 3)
        XCTAssertEqual(piece.allPitches(repetition: false).map(\.swara), [0, 2])
    }

    func testUpdateFundamentalReachesEveryPitch() {
        let raga = Raga(fundamental: 200)
        var piece = Piece(phrases: [Phrase(trajectories: [Trajectory(id: 0, pitches: [Pitch(swara: 0)], durTot: 1)], raga: raga)],
                          raga: raga)
        piece.updateFundamental(300)
        XCTAssertEqual(piece.raga.fundamental, 300)
        XCTAssertEqual(piece.allPitches()[0].frequency, 300, accuracy: 1e-9)
        XCTAssertEqual(piece.phraseGrid[0][0].raga?.fundamental, 300)
    }

    func testUnknownTopLevelKeysSurviveARoundTrip() {
        var json = Piece(phrases: [], raga: Raga()).toJSON().objectValue!
        json["futureField"] = .object(["x": .number(1)])
        json["collections"] = .array([.string("c1")])
        let out = Piece.fromJSON(.object(json)).toJSON()
        XCTAssertEqual(out["futureField"]?["x"]?.doubleValue, 1)
        XCTAssertNil(out["collections"], "server-managed metadata is stripped (PIECE-2)")
        XCTAssertNil(out["durArray"])
        XCTAssertNil(out["sectionCategorization"])
        XCTAssertNil(out["sectionStarts"])
        XCTAssertNil(out["phrases"])
    }

    func testExcerptRangeTypedAccessor() {
        var json = Piece(phrases: [], raga: Raga()).toJSON().objectValue!
        json["excerptRange"] = .null
        XCTAssertNil(Piece.fromJSON(.object(json)).excerptRange)
        XCTAssertEqual(Piece.fromJSON(.object(json)).toJSON().objectValue?["excerptRange"], .null, "null round-trips as null")
        json["excerptRange"] = .object(["start": .number(12.5), "end": .number(90)])
        var piece = Piece.fromJSON(.object(json))
        XCTAssertEqual(piece.excerptRange?.start, 12.5)
        XCTAssertEqual(piece.excerptRange?.end, 90)
        XCTAssertEqual(piece.toJSON()["excerptRange"]?["start"]?.doubleValue, 12.5)
        piece.excerptRange = (start: 1, end: 2)
        XCTAssertEqual(piece.toJSON()["excerptRange"], .object(["start": .number(1), "end": .number(2)]))
        piece.excerptRange = nil
        XCTAssertNil(piece.toJSON().objectValue?["excerptRange"], "cleared: absent, like the web's undefined")
        // Malformed reads as nil but is preserved on the wire.
        json["excerptRange"] = .object(["start": .number(1)])
        let odd = Piece.fromJSON(.object(json))
        XCTAssertNil(odd.excerptRange)
        XCTAssertEqual(odd.toJSON()["excerptRange"], .object(["start": .number(1)]))
        // Absent stays absent.
        json.removeValue(forKey: "excerptRange")
        XCTAssertNil(Piece.fromJSON(.object(json)).toJSON()["excerptRange"])
    }
}
