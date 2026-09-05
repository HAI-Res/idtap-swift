// User lookup, for the share sheet and for handing a transcription to someone else.
//
// `/allUsers` returns the WHOLE users collection with no permission clause and no session
// required (server.ts:551-559) — including everyone's email address. That is what the web
// share sheet does today, so it is what this mirrors, but it is worth knowing before
// putting the raw list in front of anyone: `UserSummary` deliberately carries only what a
// picker row needs, and `usersJSON()` is there if more is ever wanted.

import Foundation

public struct UserSummary: Codable, Sendable, Identifiable, Equatable {
    /// The Mongo `_id` — this is the `userID` that appears in every permission list.
    public var id: String
    public var name: String
    public var email: String?
    public var givenName: String?
    public var familyName: String?
    public var pictureURL: String?

    /// What a picker row should read: the display name, falling back to the email, falling
    /// back to the id, so a row is never blank.
    public var displayName: String {
        if !name.isEmpty { return name }
        if let email, !email.isEmpty { return email }
        return id
    }

    public init(id: String, name: String, email: String? = nil, givenName: String? = nil,
                familyName: String? = nil, pictureURL: String? = nil) {
        self.id = id; self.name = name; self.email = email
        self.givenName = givenName; self.familyName = familyName; self.pictureURL = pictureURL
    }
}

struct UserDocument: Decodable {
    var id: String
    var name: String?
    var email: String?
    var givenName: String?
    var familyName: String?
    var picture: String?

    enum CodingKeys: String, CodingKey {
        case _id, name, email, given_name, family_name, picture
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: ._id)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        email = try? c.decodeIfPresent(String.self, forKey: .email)
        givenName = try? c.decodeIfPresent(String.self, forKey: .given_name)
        familyName = try? c.decodeIfPresent(String.self, forKey: .family_name)
        picture = try? c.decodeIfPresent(String.self, forKey: .picture)
    }

    var summary: UserSummary {
        let assembled = [givenName ?? "", familyName ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        return UserSummary(id: id,
                           name: (name?.isEmpty == false ? name! : assembled),
                           email: email, givenName: givenName, familyName: familyName,
                           pictureURL: picture)
    }
}

extension IDTAPClient {
    /// Everyone, sorted by display name. Unfiltered and unauthenticated server-side.
    public func users() async throws -> [UserSummary] {
        let docs = try IDTAPJSON.decoder().decode([UserDocument].self, from: try await usersJSON())
        return docs.map(\.summary).sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    public func usersJSON() async throws -> Data {
        try await transport.get("/allUsers")
    }

    /// One user's display name. 404 when the id is unknown or the user has no `name`.
    ///
    /// The `userID` query value is a JSON literal — the route does
    /// `JSON.parse(req.query.userID)` (server.ts:535), so the quotes have to be on the wire,
    /// unlike every other id-in-a-query route.
    public func userName(id: String) async throws -> String {
        let data = try await transport.get("/nameFromUserID",
                                           query: [URLQueryItem(name: "userID", value: JSONQuery.string(id))])
        guard let name = try? JSONDecoder().decode(String.self, from: data) else {
            throw IDTAPAPIError.decoding("/nameFromUserID did not return a string")
        }
        return name
    }

    /// Look someone up and hand them a transcription in one step, so the caller does not
    /// have to assemble the three name fields `updateTranscriptionOwner` stamps.
    @discardableResult
    public func transferTranscription(_ transcriptionID: String,
                                      to newOwner: UserSummary,
                                      from originalOwnerID: String) async throws -> WriteResult {
        try await updateTranscriptionOwner(transcriptionID: transcriptionID,
                                           newOwnerID: newOwner.id,
                                           originalOwnerID: originalOwnerID,
                                           name: newOwner.name,
                                           givenName: newOwner.givenName,
                                           familyName: newOwner.familyName)
    }
}
