import XCTest
@testable import IDTAPAPI

/// The controlled vocabularies behind the upload form's pickers. The interesting part is the
/// wire shapes: musician documents whose keys have spaces and title case, the two different
/// shapes `/getSortedMusicians` returns depending on `verbose`, the camelCase body
/// `/addMusicianToDB` wants back, and the single continent → country → [city] document.
final class CataloguesTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-catalogue-tests/\(UUID().uuidString)", isDirectory: true)
        server.musicianDocs = try JSONSerialization.jsonObject(with: Data("""
        [
          { "_id": "m1", "Initial Name": "Banerjee, Nikhil", "Full Name": "Nikhil Banerjee",
            "First Name": "Nikhil", "Last Name": "Banerjee", "Gharana": "Maihar", "Instrument": "Sitar" },
          { "_id": "m2", "Initial Name": "Khan, Ali Akbar", "Full Name": "Ali Akbar Khan",
            "First Name": "Ali", "Middle Name": "Akbar", "Last Name": "Khan", "Gharana": "Maihar", "Instrument": "Sarod" },
          { "_id": "m3", "Initial Name": "Chatterjee, Anindo", "Last Name": "Chatterjee", "First Name": "Anindo",
            "Instrument": "Tabla" },
          { "_id": "m4", "Gharana": "Nobody" }
        ]
        """.utf8)) as! [[String: Any]]
        server.gharanaDocs = [
            ["_id": "g1", "name": "Maihar", "members": ["Nikhil Banerjee", "Ali Akbar Khan"]],
            ["_id": "g2", "name": "Farukhabad"],
            ["_id": "g3", "members": ["stray"]],
        ]
        server.ragaNames = ["Yaman", "Bhairavi", "Kafi", ""]
        server.instrumentDocs = [
            ["name": "Sitar", "kind": "melody"], ["name": "Sarod", "kind": "melody"],
            ["name": "Tabla", "kind": "percussion"], ["name": "Vocal (M)", "kind": "melody"],
        ]
        server.eventTypeNames = ["Concert", "Album", "Radio broadcast"]
        server.performanceSectionNames = ["Alap", "Jor", "Jhala", "Gat"]
        server.locationDoc = [
            "Asia": ["India": ["Kolkata", "Mumbai", "Delhi"], "Pakistan": ["Lahore"]],
            "Europe": ["Netherlands": ["Amsterdam"], "Germany": []],
        ]
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }
    func body(of path: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: server.requests(path: path)[0].body) as? [String: Any])
    }

    // MARK: - reading

    func testMusiciansDecodeTheSpacedTitleCaseKeys() async throws {
        let musicians = try await makeClient().musicians()
        XCTAssertEqual(musicians.map(\.initialName), ["Banerjee, Nikhil", "Khan, Ali Akbar", "Chatterjee, Anindo"],
                       "a document with no Initial Name is dropped")
        let khan = musicians[1]
        XCTAssertEqual(khan.id, "Khan, Ali Akbar", "the catalogue key is the Initial Name")
        XCTAssertEqual(khan.fullName, "Ali Akbar Khan")
        XCTAssertEqual(khan.firstName, "Ali")
        XCTAssertEqual(khan.middleName, "Akbar")
        XCTAssertEqual(khan.lastName, "Khan")
        XCTAssertEqual(khan.gharana, "Maihar")
        XCTAssertEqual(khan.instrument, "Sarod")
        XCTAssertEqual(khan.displayName, "Ali Akbar Khan")
        let anindo = musicians[2]
        XCTAssertNil(anindo.fullName); XCTAssertNil(anindo.gharana)
        XCTAssertEqual(anindo.displayName, "Chatterjee, Anindo", "falls back to the initial name")

        let req = server.requests(path: "/getAllMusicians")[0]
        XCTAssertEqual(req.method, "GET")
    }

    /// Two different shapes from one route: a bare array of names, or projected documents.
    func testSortedMusiciansHandlesBothShapes() async throws {
        let client = makeClient()
        let names = try await client.sortedMusicians()
        XCTAssertEqual(names.map(\.initialName), ["Banerjee, Nikhil", "Chatterjee, Anindo", "Khan, Ali Akbar"],
                       "server-sorted by last name")
        XCTAssertNil(names[0].firstName, "the terse shape carries names only")
        XCTAssertEqual(server.requests(path: "/getSortedMusicians")[0].query["verbose"], "false")

        let verbose = try await client.sortedMusicians(verbose: true)
        XCTAssertEqual(verbose.map(\.initialName), names.map(\.initialName))
        XCTAssertEqual(verbose[2].firstName, "Ali")
        XCTAssertEqual(verbose[2].middleName, "Akbar")
        XCTAssertEqual(verbose[2].lastName, "Khan")
        XCTAssertNil(verbose[2].gharana, "the verbose projection does not include gharana or instrument")
        XCTAssertEqual(server.requests(path: "/getSortedMusicians")[1].query["verbose"], "true")
    }

    func testGharanasRagasEventTypesAndSections() async throws {
        let client = makeClient()
        let gharanas = try await client.gharanas()
        XCTAssertEqual(gharanas.map(\.name), ["Maihar", "Farukhabad"], "a nameless document is dropped")
        XCTAssertEqual(gharanas[0].members, ["Nikhil Banerjee", "Ali Akbar Khan"])
        XCTAssertEqual(gharanas[1].members, [], "missing members is an empty list")
        XCTAssertEqual(gharanas[0].id, "Maihar")

        let ragas = try await client.ragaNames()
        XCTAssertEqual(ragas, ["Bhairavi", "Kafi", "Yaman"], "server-sorted, empties dropped")
        let types = try await client.eventTypeNames()
        XCTAssertEqual(types, ["Concert", "Album", "Radio broadcast"])
        let sections = try await client.performanceSectionNames()
        XCTAssertEqual(sections, ["Alap", "Jor", "Jhala", "Gat"])

        // all public: no cookie required, and none of them is a mutation
        for path in ["/getAllGharanas", "/getRagaNames", "/getEventTypes", "/getPerformanceSections"] {
            XCTAssertEqual(server.requests(path: path)[0].method, "GET", path)
        }
    }

    /// `if (req.query.melody)` — the filter is on whenever the parameter is present at all,
    /// so it must be absent, not "false", when every instrument is wanted.
    func testInstrumentNamesSendsTheMelodyFilterOnlyWhenAsked() async throws {
        let client = makeClient()
        let all = try await client.instrumentNames()
        XCTAssertEqual(all, ["Sitar", "Sarod", "Tabla", "Vocal (M)"])
        XCTAssertNil(server.requests(path: "/getInstruments")[0].query["melody"], "absent, not \"false\"")

        let melody = try await client.instrumentNames(melodyOnly: true)
        XCTAssertEqual(melody, ["Sitar", "Sarod", "Vocal (M)"])
        XCTAssertNotNil(server.requests(path: "/getInstruments")[1].query["melody"])
    }

    func testLocationCatalogueIsTheOneDocumentAsATree() async throws {
        let catalogue = try await makeClient().locationCatalogue()
        XCTAssertEqual(catalogue.continents, ["Asia", "Europe"])
        XCTAssertEqual(catalogue.countries(in: "Asia"), ["India", "Pakistan"])
        XCTAssertEqual(catalogue.cities(in: "Asia", country: "India"), ["Delhi", "Kolkata", "Mumbai"])
        XCTAssertEqual(catalogue.cities(in: "Europe", country: "Germany"), [])
        XCTAssertEqual(catalogue.cities(in: "Europe", country: "Atlantis"), [])
        XCTAssertEqual(catalogue.continent(ofCountry: "Netherlands"), "Europe")
        XCTAssertNil(catalogue.continent(ofCountry: "Atlantis"))
    }

    /// The document carries whatever else the collection has picked up (`_id`, at least);
    /// only object-valued keys are continents.
    func testLocationCatalogueIgnoresStrayFields() throws {
        let json = Data(#"{"_id":"abc123","updated":"2024-01-01","Asia":{"India":["Kolkata",""],"Nepal":"not a list"}}"#.utf8)
        let catalogue = try LocationCatalogue(json: json)
        XCTAssertEqual(catalogue.continents, ["Asia"])
        XCTAssertEqual(catalogue.cities(in: "Asia", country: "India"), ["Kolkata"], "empty names dropped")
        XCTAssertEqual(catalogue.cities(in: "Asia", country: "Nepal"), [], "a malformed country is empty, not fatal")
        XCTAssertThrowsError(try LocationCatalogue(json: Data("[]".utf8)))
    }

    // MARK: - adding

    func testAddMusicianSendsCamelCaseAndTheServerStoresSpacedKeys() async throws {
        let client = makeClient()
        let id = try await client.addMusician(MusicianDraft(initialName: "Shankar, Ravi", fullName: "Ravi Shankar",
                                                            gharana: "Maihar", instrument: "Sitar"))
        XCTAssertFalse(id.isEmpty)
        let sent = try body(of: "/addMusicianToDB")
        XCTAssertEqual(sent["initName"] as? String, "Shankar, Ravi", "the route's own body keys")
        XCTAssertEqual(sent["fullName"] as? String, "Ravi Shankar")
        XCTAssertEqual(sent["gharana"] as? String, "Maihar")
        XCTAssertEqual(sent["instrument"] as? String, "Sitar")
        XCTAssertNil(sent["Initial Name"], "the spaced keys are the document's, not the request's")
        let stored = try XCTUnwrap(server.musicianDocs.last)
        XCTAssertEqual(stored["Initial Name"] as? String, "Shankar, Ravi")
        XCTAssertEqual(stored["Instrument"] as? String, "Sitar")

        let req = server.requests(path: "/addMusicianToDB")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")

        // the list now has it — and "add" never de-duplicates, so a second add is a second row
        let afterOne = try await client.musicians()
        XCTAssertEqual(afterOne.count, 4)
        _ = try await client.addMusician(MusicianDraft(initialName: "Shankar, Ravi"))
        let afterTwo = try await client.musicians()
        XCTAssertEqual(afterTwo.count, 5)
    }

    func testAddGharanaAndRaga() async throws {
        let client = makeClient()
        let gid = try await client.addGharana(name: "Imdadkhani", members: ["Vilayat Khan"])
        XCTAssertFalse(gid.isEmpty)
        let gharanaBody = try body(of: "/addGharanaToDB")
        XCTAssertEqual(gharanaBody["name"] as? String, "Imdadkhani")
        XCTAssertEqual(gharanaBody["members"] as? [String], ["Vilayat Khan"])
        let gharanas = try await client.gharanas()
        XCTAssertEqual(gharanas.map(\.name), ["Maihar", "Farukhabad", "Imdadkhani"])

        let rid = try await client.addRaga("Marwa")
        XCTAssertFalse(rid.isEmpty)
        XCTAssertEqual(try body(of: "/addRaagToDB")["raag"] as? String, "Marwa", "the key is `raag`")
        let ragas = try await client.ragaNames()
        XCTAssertTrue(ragas.contains("Marwa"))
    }

    func testAddCountryAndCityExtendTheLocationDocument() async throws {
        let client = makeClient()
        let country = try await client.addCountry("Bangladesh", continent: "Asia")
        XCTAssertTrue(country.acknowledged)
        let countryBody = try body(of: "/addCountryToDB")
        XCTAssertEqual(countryBody["country"] as? String, "Bangladesh")
        XCTAssertEqual(countryBody["continent"] as? String, "Asia")

        let city = try await client.addCity("Dhaka", country: "Bangladesh", continent: "Asia")
        XCTAssertTrue(city.acknowledged)
        let cityBody = try body(of: "/addCityToDB")
        XCTAssertEqual(cityBody["city"] as? String, "Dhaka")
        XCTAssertEqual(cityBody["country"] as? String, "Bangladesh")
        XCTAssertEqual(cityBody["continent"] as? String, "Asia")

        let catalogue = try await client.locationCatalogue()
        XCTAssertEqual(catalogue.countries(in: "Asia"), ["Bangladesh", "India", "Pakistan"])
        XCTAssertEqual(catalogue.cities(in: "Asia", country: "Bangladesh"), ["Dhaka"])
    }

    func testTheAddsNeedASessionButTheReadsDoNot() async throws {
        server.sessionValid = false
        let client = makeClient()
        let musicians = try await client.musicians()
        XCTAssertEqual(musicians.count, 3, "reads are public")
        _ = try await client.locationCatalogue()
        do {
            _ = try await client.addRaga("nope")
            XCTFail("expected 401")
        } catch IDTAPAPIError.notSignedIn {}
        do {
            _ = try await client.addCity("nope", country: "x", continent: "y")
            XCTFail("expected 401")
        } catch IDTAPAPIError.notSignedIn {}
        XCTAssertFalse(server.ragaNames.contains("nope"))
    }
}
