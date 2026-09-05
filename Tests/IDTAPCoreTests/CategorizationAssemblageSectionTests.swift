import XCTest
@testable import IDTAPCore

final class PhraseCategorizationTests: XCTestCase {
    func testCheckboxesAreIndependentAndValidated() throws {
        var p = EditFixtures.sitarPiece()
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .phrase, "Mohra", true)
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .phrase, "Jhala", true)
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .elaboration, "Tihai", true)
        let ph = p.phraseGrid[0][0]
        XCTAssertEqual(ph.activePhraseCategories(.phrase), ["Mohra", "Jhala"], "multi-select, reference order")
        XCTAssertTrue(ph.phraseCategory(.elaboration, "Tihai"))
        XCTAssertFalse(ph.phraseCategory(.incidental, "Pause"))
        XCTAssertThrowsError(try p.setPhraseCategory(track: 0, phraseIdx: 0, .phrase, "Nope", true))
        XCTAssertThrowsError(try p.setPhraseCategory(track: 0, phraseIdx: 5, .phrase, "Mohra", true))
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .phrase, "Mohra", false)
        XCTAssertEqual(p.phraseGrid[0][0].activePhraseCategories(.phrase), ["Jhala"])
        try p.clearPhraseCategories(track: 0, phraseIdx: 0, .phrase)
        XCTAssertEqual(p.phraseGrid[0][0].activePhraseCategories(.phrase), [])
        XCTAssertTrue(p.phraseGrid[0][0].phraseCategory(.elaboration, "Tihai"), "other groups untouched")
        // The query engine sees the label.
        var o = QueryOptions(); o.category = .elaborationType; o.elaborationType = "Tihai"
        XCTAssertEqual(try Query(piece: p, options: o).identifiers, [.phrase(0)])
        XCTAssertEqual(PhraseCategoryGroup.allCases.map { $0.keys.count }, [8, 13, 5, 2, 4])
        assertSettled(p)
    }

    func testAdHocCategories() throws {
        var p = EditFixtures.sitarPiece()
        try p.setAdHocPhraseCategory(track: 0, phraseIdx: 1, index: 1, "meend-heavy")
        XCTAssertEqual(p.phraseGrid[0][1].adHocCategorizationGrid, ["", "meend-heavy"])
        try p.setAdHocPhraseCategory(track: 0, phraseIdx: 1, index: 0, "fast")
        try p.removeLastAdHocPhraseCategory(track: 0, phraseIdx: 1)
        XCTAssertEqual(p.phraseGrid[0][1].adHocCategorizationGrid, ["fast"])
        try p.removeLastAdHocPhraseCategory(track: 0, phraseIdx: 1)
        XCTAssertEqual(p.phraseGrid[0][1].adHocCategorizationGrid, ["fast"], "never below one")
        p.phraseGrid[0][1].addAdHocCategory("late")
        XCTAssertEqual(Piece.fromJSON(p.toJSON()).phraseGrid[0][1].adHocCategorizationGrid, ["fast", "late"])
        assertSettled(p)
    }

    func testLegacyCategorizationWithoutAGroupIsHealedOnWrite() throws {
        var p = EditFixtures.sitarPiece()
        var cat = p.phraseGrid[0][0].categorizationGrid[0].objectValue!
        cat.removeValue(forKey: "Incidental")
        p.phraseGrid[0][0].categorizationGrid[0] = .object(cat)
        XCTAssertFalse(p.phraseGrid[0][0].phraseCategory(.incidental, "Pause"))
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .incidental, "Pause", true)
        XCTAssertEqual(p.phraseGrid[0][0].activePhraseCategories(.incidental), ["Pause"])
    }
}

final class AssemblageTests: XCTestCase {
    private func piece() -> Piece {
        // Three phrases so strands have something to thread.
        var p = EditFixtures.sitarPiece()
        p.phraseGrid[0].append(Phrase(trajectories: [Trajectory(id: 0, pitches: [EditFixtures.pitch(0)], durTot: 1)], raga: EditFixtures.raga))
        p.settleAfterEdit()
        return p
    }
    private func ids(_ p: Piece) -> [String] { p.phraseGrid[0].map(\.uniqueId) }

    func testDescriptorRoundTrip() throws {
        let p = piece()
        let pid = ids(p)
        var a = Assemblage(instrument: .sitar, name: "Sthai")
        let s = try a.addStrand("A")
        try a.addPhrase(pid[0], strandId: s)
        try a.addPhrase(pid[1])
        let d = a.descriptor
        XCTAssertEqual(d.string("name"), "Sthai")
        XCTAssertEqual(d.string("instrument"), "Sitar")
        XCTAssertEqual(d.strings("loosePhraseIDs"), [pid[1]])
        XCTAssertEqual(d.array("strands")?.first?.strings("phraseIDs"), [pid[0]])
        let back = try Assemblage.fromDescriptor(d, phrases: p.phraseGrid[0])
        XCTAssertEqual(back, a)
        XCTAssertEqual(back.descriptor.serialized(), d.serialized())
        // Unknown ids refuse.
        var bad = d.objectValue!; bad["loosePhraseIDs"] = .strings(["nope"])
        XCTAssertThrowsError(try Assemblage.fromDescriptor(.object(bad), phrases: p.phraseGrid[0]))
        var bad2 = d.objectValue!
        bad2["strands"] = .array([.object(["label": .string("B"), "id": .string("b"), "phraseIDs": .strings(["nope"])])])
        XCTAssertThrowsError(try Assemblage.fromDescriptor(.object(bad2), phrases: p.phraseGrid[0]))
    }

    func testOperationsAndErrors() throws {
        let p = piece()
        let pid = ids(p)
        var a = Assemblage(instrument: .sitar, name: "x")
        let s1 = try a.addStrand("one"), s2 = try a.addStrand("two")
        XCTAssertThrowsError(try a.addStrand("one"), "duplicate label")
        try a.addPhrase(pid[0], strandId: s1)
        try a.addPhrase(pid[1])
        XCTAssertThrowsError(try a.addPhrase(pid[0]), "already in the assemblage")
        XCTAssertThrowsError(try a.addPhrase(pid[2], strandId: "missing"))
        XCTAssertEqual(a.loosePhraseIDs, [pid[1]])
        try a.movePhraseToStrand(pid[1], s2)
        XCTAssertEqual(a.strands[1].phraseIDs, [pid[1]])
        XCTAssertEqual(a.loosePhraseIDs, [])
        try a.movePhraseToStrand(pid[1], s1)
        XCTAssertEqual(a.strands.map(\.phraseIDs), [[pid[0], pid[1]], []])
        try a.movePhraseToStrand(pid[0], nil)
        XCTAssertEqual(a.loosePhraseIDs, [pid[0]], "no target: becomes loose")
        XCTAssertThrowsError(try a.movePhraseToStrand(pid[2], s1), "not in the assemblage")
        try a.removeStrand(s2)
        XCTAssertThrowsError(try a.removeStrand(s2))
        try a.removePhrase(pid[1])
        XCTAssertEqual(a.strands[0].phraseIDs, [])
        XCTAssertThrowsError(try a.removePhrase(pid[1]))
        XCTAssertEqual(a.phrases(ofStrand: s1, in: p), [])
        XCTAssertEqual(a.loosePhrases(in: p).map(\.uniqueId), [pid[0]])
    }

    func testPieceKeepsDescriptorsInSync() throws {
        var p = piece()
        let pid = ids(p)
        let aid = try p.createAssemblage(track: 0, name: "  Gat ")
        XCTAssertEqual(p.assemblageDescriptors.count, 1)
        XCTAssertEqual(try p.assemblage(id: aid).name, "Gat")
        let sid = try p.addStrand(toAssemblage: aid, label: "line 1")
        try p.addPhrase(toAssemblage: aid, phraseId: pid[0], strandId: sid)
        try p.addPhrase(toAssemblage: aid, phraseId: pid[2])
        try p.addPhrase(toAssemblage: aid, phraseId: pid[1])
        var a = try p.assemblage(id: aid)
        XCTAssertEqual(a.strands[0].phraseIDs, [pid[0]])
        XCTAssertEqual(a.loosePhrases(in: p).map(\.uniqueId), [pid[1], pid[2]], "loose phrases by start time")
        try p.movePhrase(inAssemblage: aid, phraseId: pid[2], toStrand: sid)
        try p.renameStrand(inAssemblage: aid, strandId: sid, "opening")
        try p.renameAssemblage(id: aid, "Gat 1")
        a = try p.assemblage(id: aid)
        XCTAssertEqual(a.strands[0].label, "opening")
        XCTAssertEqual(a.phrases(ofStrand: sid, in: p).map(\.uniqueId), [pid[0], pid[2]])
        XCTAssertEqual(a.name, "Gat 1")
        // The descriptor on the piece is what the wire carries, and it reloads to the same thing.
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(try again.assemblages(), [a])
        XCTAssertEqual(again.toJSON().serialized(), p.toJSON().serialized())
        try p.removePhrase(fromAssemblage: aid, phraseId: pid[0])
        try p.removeStrand(fromAssemblage: aid, strandId: sid)
        XCTAssertEqual(try p.assemblage(id: aid).loosePhraseIDs, [pid[1], pid[2]])
        XCTAssertThrowsError(try p.addPhrase(toAssemblage: aid, phraseId: "ghost"))
        XCTAssertThrowsError(try p.createAssemblage(track: 0, name: "   "))
        try p.deleteAssemblage(id: aid)
        XCTAssertTrue(p.assemblageDescriptors.isEmpty)
        XCTAssertThrowsError(try p.deleteAssemblage(id: aid))
        assertSettled(p)
    }

    func testAssemblagesGetterRefusesStaleDescriptors() throws {
        var p = piece()
        let aid = try p.createAssemblage(track: 0, name: "g")
        try p.addPhrase(toAssemblage: aid, phraseId: ids(p)[2])
        try p.deletePhraseDivision(track: 0, phraseIdx: 2)   // the phrase is gone, the descriptor still names it
        XCTAssertThrowsError(try p.assemblages(), "as the reference's getter throws")
    }
}

final class SectionTests: XCTestCase {
    func testSectionsGridAndAggregates() throws {
        var p = EditFixtures.sitarPiece()
        try p.setSectionStart(track: 0, phraseIdx: 1, true)
        try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Tala", choice: "Rupak")
        try p.setAdHocSectionField(track: 0, sectionIdx: 1, index: 0, "fast")
        let sections = p.sections
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections.map { $0.phrases.count }, [1, 1])
        XCTAssertEqual(sections[1].categorization["Tala"]?["Rupak"]?.boolValue, true)
        XCTAssertEqual(sections[1].adHocCategorization, ["fast"])
        XCTAssertEqual(sections[1].trajectories.map(\.id), [7, 0])
        XCTAssertEqual(sections[1].allPitches().count, 3)
        XCTAssertEqual(sections[1].allPitches(repetition: false).map(\.swara), [4, 2, 0])
        XCTAssertEqual(p.sectionsGrid.count, 1)
        let one = EditFixtures.vocalPiece()
        XCTAssertEqual(one.sections.count, 1)
        XCTAssertEqual(one.sections[0].phrases.count, 1)
        XCTAssertEqual(Section().categorization["Top Level"]?.stringValue, "None")
    }

    func testNoteViewPhrase() {
        let p = EditFixtures.sitarPiece()
        // Phrase 0: bend (kept), silence (no pitches), fixed P with a default pluck (kept).
        let nv = p.phraseGrid[0][0].toNoteViewPhrase()
        XCTAssertEqual(nv.pitches.map(\.swara), [0, 4, 4])
        XCTAssertEqual(nv.durTot ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(nv.startTime, 0)
        XCTAssertEqual(nv.raga?.fundamental, 240)
        let v = EditFixtures.vocalPiece()
        // A vocal fixed trajectory without articulations contributes nothing.
        XCTAssertEqual(v.phraseGrid[0][0].toNoteViewPhrase().pitches.map(\.swara), [0, 1, 2])
        XCTAssertEqual(NoteViewPhrase().pitches, [])
    }
}
