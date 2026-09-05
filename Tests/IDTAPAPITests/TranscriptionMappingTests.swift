import XCTest
@testable import IDTAPAPI

/// A document set in the exact shape of the `/getAllTranscriptions` projection
/// (server.ts:441-458), including the legacy variants that are still in the collection.
enum TranscriptionFixtures {
    static let me = "507f1f77bcf86cd799439011"
    static let other = "62f9c1a0b8d4e51234567890"

    static let projection = """
    [
      {
        "_id": "63445d13dc8b9023a09747a6",
        "title": "Raag Yaman — alap",
        "dateCreated": "2022-10-10T18:22:11.000Z",
        "dateModified": "2024-03-02T09:14:00.512Z",
        "location": "Kolkata",
        "durTot": 1543.2109,
        "raga": { "name": "Yaman" },
        "userID": "507f1f77bcf86cd799439011",
        "permissions": "Private",
        "name": "Jon Myers",
        "family_name": "Myers",
        "given_name": "Jon",
        "audioID": "63445c9edc8b9023a0974789",
        "instrumentation": ["Sitar"],
        "explicitPermissions": { "edit": [], "view": [], "publicView": false },
        "soloist": "Nikhil Banerjee",
        "soloInstrument": "Sitar"
      },
      {
        "_id": "63445d13dc8b9023a09747b1",
        "title": "Shared for editing",
        "dateModified": "2024-05-19T22:01:45.000Z",
        "durTot": 900,
        "raga": { "name": "Bhairavi" },
        "userID": "62f9c1a0b8d4e51234567890",
        "permissions": "Private",
        "family_name": "Doe",
        "given_name": "Jane",
        "audioID": "63445c9edc8b9023a097478a",
        "instrumentation": ["Sarod", "Tabla"],
        "explicitPermissions": { "edit": ["507f1f77bcf86cd799439011"], "view": [], "publicView": false }
      },
      {
        "_id": "63445d13dc8b9023a09747c2",
        "title": "Public read-only",
        "userID": "62f9c1a0b8d4e51234567890",
        "raga": { "name": "Malkauns" },
        "audioID": "63445c9edc8b9023a097478b",
        "instrumentation": ["Vocal (M)"],
        "explicitPermissions": { "edit": [], "view": [], "publicView": true }
      },
      {
        "_id": "5c9edc8b9023a0974789ffff",
        "userID": "62f9c1a0b8d4e51234567890",
        "permissions": "Publicly Editable",
        "instrumentation": "Sitar",
        "dateModified": 1698765432000,
        "name": "Old Record"
      }
    ]
    """
}

final class TranscriptionMappingTests: XCTestCase {
    func decodeAll() throws -> [TranscriptionDocument] {
        try IDTAPJSON.decoder().decode([TranscriptionDocument].self,
                                       from: Data(TranscriptionFixtures.projection.utf8))
    }

    func testMapsTheProjectionToSummaries() throws {
        let docs = try decodeAll()
        XCTAssertEqual(docs.count, 4)
        let summaries = docs.map { $0.summary(actorID: TranscriptionFixtures.me) }

        XCTAssertEqual(summaries[0].id, "63445d13dc8b9023a09747a6")
        XCTAssertEqual(summaries[0].title, "Raag Yaman — alap")
        XCTAssertEqual(summaries[0].ragaName, "Yaman")
        XCTAssertEqual(summaries[0].audioID, "63445c9edc8b9023a0974789")
        XCTAssertEqual(summaries[0].instrumentation, ["Sitar"])
        XCTAssertEqual(summaries[0].durTot ?? 0, 1543.2109, accuracy: 1e-6)
        XCTAssertEqual(summaries[0].ownerName, "Jon Myers")
        XCTAssertEqual(summaries[0].soloist, "Nikhil Banerjee")
        XCTAssertEqual(summaries[0].soloInstrument, "Sitar")
        XCTAssertEqual(summaries[0].location, "Kolkata")
        XCTAssertNotNil(summaries[0].dateCreated)
        XCTAssertNotNil(summaries[0].dateModified)
    }

    func testCanEditFollowsTheServerRule() throws {
        let summaries = try decodeAll().map { $0.summary(actorID: TranscriptionFixtures.me) }
        XCTAssertTrue(summaries[0].canEdit, "owner")
        XCTAssertTrue(summaries[1].canEdit, "explicitPermissions.edit contains me")
        XCTAssertFalse(summaries[2].canEdit, "publicView is read-only")
        XCTAssertTrue(summaries[2].canView)
        XCTAssertTrue(summaries[3].canEdit, "legacy 'Publicly Editable'")
    }

    func testLoggedOutSeesOnlyThePublicOnes() throws {
        let summaries = try decodeAll().map { $0.summary(actorID: nil) }
        XCTAssertFalse(summaries[0].canView)
        XCTAssertFalse(summaries[1].canView)
        XCTAssertTrue(summaries[2].canView)
        XCTAssertTrue(summaries[3].canView)
        XCTAssertFalse(summaries[0].canEdit)
        XCTAssertTrue(summaries[3].canEdit, "legacy 'Publicly Editable' grants edit even logged out")
    }

    func testLegacyDocumentSurvives() throws {
        let doc = try decodeAll()[3]
        let summary = doc.summary(actorID: TranscriptionFixtures.me)
        XCTAssertEqual(summary.title, "Untitled", "documents without a title still list")
        XCTAssertEqual(summary.instrumentation, ["Sitar"], "instrumentation was a bare string")
        XCTAssertNil(summary.ragaName)
        XCTAssertNil(summary.audioID)
        XCTAssertEqual(summary.ownerName, "Old Record")
        // epoch-milliseconds date, not an ISO string
        XCTAssertEqual(summary.dateModified?.timeIntervalSince1970 ?? 0, 1698765432, accuracy: 1)
    }

    func testDatesParseWithAndWithoutFractionalSeconds() throws {
        let docs = try decodeAll()
        XCTAssertEqual(docs[0].dateModified?.timeIntervalSince1970 ?? 0, 1709370840.512, accuracy: 0.01)
        XCTAssertEqual(docs[1].dateModified?.timeIntervalSince1970 ?? 0, 1716156105, accuracy: 1)
    }

    func testSummaryIsCodableForOfflineCaching() throws {
        let summary = try decodeAll()[0].summary(actorID: TranscriptionFixtures.me)
        let round = try JSONDecoder().decode(TranscriptionSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(round, summary)
    }
}
