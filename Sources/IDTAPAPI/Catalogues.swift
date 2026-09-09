// The controlled vocabularies the upload form fills its pickers from: musicians, gharanas,
// ragas, instruments, event types, performance sections, and the continent → country → city
// tree.
//
// All of the GETs are public and unauthenticated; all of the `add…` writes need a session
// and the CSRF header. None of the add routes check for duplicates, so "add" here means
// "insert another one" — check the existing list first, which is why every add is paired
// with a fetch on the same type.

import Foundation

/// One row of the musicians collection. The document's keys have spaces and title case
/// (`'Initial Name'`, `'Full Name'`), which is why this is a hand-written decoder.
public struct Musician: Codable, Sendable, Identifiable, Equatable {
    /// The catalogue's key: "Surname, Forename" as typed into the form.
    public var initialName: String
    public var id: String { initialName }
    public var fullName: String?
    public var firstName: String?
    public var middleName: String?
    public var lastName: String?
    public var gharana: String?
    public var instrument: String?

    public var displayName: String {
        if let fullName, !fullName.isEmpty { return fullName }
        return initialName
    }

    public init(initialName: String, fullName: String? = nil, firstName: String? = nil,
                middleName: String? = nil, lastName: String? = nil,
                gharana: String? = nil, instrument: String? = nil) {
        self.initialName = initialName; self.fullName = fullName; self.firstName = firstName
        self.middleName = middleName; self.lastName = lastName
        self.gharana = gharana; self.instrument = instrument
    }

    enum CodingKeys: String, CodingKey {
        case initialName = "Initial Name", fullName = "Full Name", firstName = "First Name"
        case middleName = "Middle Name", lastName = "Last Name", gharana = "Gharana"
        case instrument = "Instrument"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        initialName = ((try? c.decodeIfPresent(String.self, forKey: .initialName)) ?? nil) ?? ""
        fullName = try? c.decodeIfPresent(String.self, forKey: .fullName)
        firstName = try? c.decodeIfPresent(String.self, forKey: .firstName)
        middleName = try? c.decodeIfPresent(String.self, forKey: .middleName)
        lastName = try? c.decodeIfPresent(String.self, forKey: .lastName)
        gharana = try? c.decodeIfPresent(String.self, forKey: .gharana)
        instrument = try? c.decodeIfPresent(String.self, forKey: .instrument)
    }
}

/// What `/addMusicianToDB` accepts. Its four fields are the only ones that route writes —
/// the split first/middle/last names that `/getSortedMusicians?verbose=true` returns are
/// populated by other tooling, not by this form.
public struct MusicianDraft: Sendable, Equatable {
    public var initialName: String
    public var fullName: String?
    public var gharana: String?
    public var instrument: String?
    public init(initialName: String, fullName: String? = nil, gharana: String? = nil,
                instrument: String? = nil) {
        self.initialName = initialName; self.fullName = fullName
        self.gharana = gharana; self.instrument = instrument
    }
    var wireDictionary: [String: Any] {
        ["Initial Name": initialName, "Full Name": fullName ?? "",
         "Gharana": gharana ?? "", "Instrument": instrument ?? ""]
    }
    /// `/addMusicianToDB` reads camelCase body keys and rewrites them into the spaced ones.
    var addRouteBody: [String: Any] {
        ["initName": initialName, "fullName": fullName ?? "",
         "gharana": gharana ?? "", "instrument": instrument ?? ""]
    }
}

public struct Gharana: Codable, Sendable, Identifiable, Equatable {
    public var name: String
    public var id: String { name }
    public var members: [String]
    public init(name: String, members: [String] = []) { self.name = name; self.members = members }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
        members = ((try? c.decodeIfPresent([String].self, forKey: .members)) ?? nil) ?? []
    }
    enum CodingKeys: String, CodingKey { case name, members }
}

/// `/getLocationObject` returns one document shaped continent → country → [city].
public struct LocationCatalogue: Sendable, Equatable {
    public var tree: [String: [String: [String]]]
    public init(tree: [String: [String: [String]]] = [:]) { self.tree = tree }

    public var continents: [String] { tree.keys.sorted() }
    public func countries(in continent: String) -> [String] { (tree[continent] ?? [:]).keys.sorted() }
    public func cities(in continent: String, country: String) -> [String] {
        (tree[continent]?[country] ?? []).sorted()
    }
    /// Which continent a country sits under, for filling in a partially-known location.
    public func continent(ofCountry country: String) -> String? {
        continents.first { tree[$0]?[country] != nil }
    }

    /// Hand-decoded: the document's keys are the data, and it carries whatever other stray
    /// fields the collection has picked up, which a synthesised decoder would choke on.
    public init(json: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw IDTAPAPIError.decoding("/getLocationObject did not return an object")
        }
        var tree: [String: [String: [String]]] = [:]
        for (continent, countries) in object {
            guard let countries = countries as? [String: Any] else { continue }
            var byCountry: [String: [String]] = [:]
            for (country, cities) in countries {
                byCountry[country] = (cities as? [String])?.filter { !$0.isEmpty } ?? []
            }
            tree[continent] = byCountry
        }
        self.tree = tree
    }
}

extension IDTAPClient {

    // MARK: - reading the catalogues

    /// Every musician record, with gharana and instrument.
    public func musicians() async throws -> [Musician] {
        let data = try await transport.get("/getAllMusicians")
        return try IDTAPJSON.decoder().decode([Musician].self, from: data)
            .filter { !$0.initialName.isEmpty }
    }

    /// Musician names only, sorted by the server (last, first, middle). `verbose` adds the
    /// split name fields; without it the route returns a bare array of strings, so the two
    /// shapes are different and this returns the richer one either way.
    public func sortedMusicians(verbose: Bool = false) async throws -> [Musician] {
        let data = try await transport.get("/getSortedMusicians",
                                           query: [URLQueryItem(name: "verbose", value: verbose ? "true" : "false")])
        if verbose {
            return try IDTAPJSON.decoder().decode([Musician].self, from: data)
                .filter { !$0.initialName.isEmpty }
        }
        return try JSONDecoder().decode([String].self, from: data)
            .filter { !$0.isEmpty }
            .map { Musician(initialName: $0) }
    }

    public func gharanas() async throws -> [Gharana] {
        let data = try await transport.get("/getAllGharanas")
        return try IDTAPJSON.decoder().decode([Gharana].self, from: data)
            .filter { !$0.name.isEmpty }
    }

    /// Raga names, server-sorted.
    public func ragaNames() async throws -> [String] {
        try await stringList("/getRagaNames")
    }

    /// Instrument names. `melodyOnly` restricts to `kind: 'melody'` — the soloist picker
    /// wants that, the accompanist picker does not.
    public func instrumentNames(melodyOnly: Bool = false) async throws -> [String] {
        // Any value at all turns the filter on server-side: the check is `if (req.query.melody)`.
        let query = melodyOnly ? [URLQueryItem(name: "melody", value: "true")] : []
        let data = try await transport.get("/getInstruments", query: query)
        return try JSONDecoder().decode([String].self, from: data)
    }

    public func eventTypeNames() async throws -> [String] {
        try await stringList("/getEventTypes")
    }

    public func performanceSectionNames() async throws -> [String] {
        try await stringList("/getPerformanceSections")
    }

    public func locationCatalogue() async throws -> LocationCatalogue {
        try LocationCatalogue(json: try await transport.get("/getLocationObject"))
    }

    // MARK: - adding to them
    //
    // None of these de-duplicate server-side. Check the corresponding list first.

    @discardableResult
    public func addMusician(_ draft: MusicianDraft) async throws -> String {
        let data = try await transport.postJSON("/addMusicianToDB",
                                                body: try JSONSerialization.data(withJSONObject: draft.addRouteBody))
        return try IDTAPClient.insertedID(from: data, route: "/addMusicianToDB")
    }

    @discardableResult
    public func addGharana(name: String, members: [String] = []) async throws -> String {
        let data = try await transport.postJSON("/addGharanaToDB",
                                                body: try JSONSerialization.data(withJSONObject: [
                                                    "name": name, "members": members]))
        return try IDTAPClient.insertedID(from: data, route: "/addGharanaToDB")
    }

    /// Add a country under a continent. The location document is a single row updated in
    /// place, so this cannot create the document — only extend it.
    @discardableResult
    public func addCountry(_ country: String, continent: String) async throws -> WriteResult {
        try await postWrite("/addCountryToDB", ["country": country, "continent": continent])
    }

    @discardableResult
    public func addCity(_ city: String, country: String, continent: String) async throws -> WriteResult {
        try await postWrite("/addCityToDB", ["city": city, "country": country, "continent": continent])
    }

    @discardableResult
    public func addRaga(_ name: String) async throws -> String {
        let data = try await transport.postJSON("/addRaagToDB",
                                                body: try JSONSerialization.data(withJSONObject: ["raag": name]))
        return try IDTAPClient.insertedID(from: data, route: "/addRaagToDB")
    }

    private func stringList(_ path: String) async throws -> [String] {
        let data = try await transport.get(path)
        return try JSONDecoder().decode([String].self, from: data).filter { !$0.isEmpty }
    }
}
