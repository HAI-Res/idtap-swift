// Library management: creating, cloning, retitling, re-owning and deleting transcriptions.
//
// Every route here is `requireSession + requireCsrfHeader` and re-checks ownership on the
// server, which is the only check that counts. The `canEdit`/`canView` flags on a summary
// are a UI convenience — they say what the server is *likely* to allow, computed from the
// same rules (`Authz`), so a button can be greyed out instead of failing.
//
// Note the two different permission fields, because the server has two routes and they do
// different things:
//   /updateTranscriptionPermissions  writes the LEGACY string  `permissions`
//   /updateVisibility                writes the CURRENT object `explicitPermissions`
// `PermissionsUpdate` is the second one. Both are owner-only.

import Foundation

/// The current sharing shape: who may edit, who may view, and whether anyone may view.
/// Mirrors `explicitPermissions` in the documents and `ExplicitPermissions` in
/// idtap-platform/shared/authz.ts.
public struct PermissionsUpdate: Codable, Sendable, Equatable {
    public var edit: [String]
    public var view: [String]
    public var publicView: Bool

    public init(edit: [String] = [], view: [String] = [], publicView: Bool = false) {
        self.edit = edit; self.view = view; self.publicView = publicView
    }

    public init(_ existing: ExplicitPermissions) {
        self.init(edit: existing.edit, view: existing.view, publicView: existing.publicView)
    }

    /// Nobody but the owner.
    public static let `private` = PermissionsUpdate()
    /// Anyone may read.
    public static let publiclyViewable = PermissionsUpdate(publicView: true)

    public var explicitPermissions: ExplicitPermissions {
        ExplicitPermissions(edit: edit, view: view, publicView: publicView)
    }

    /// Grant edit. A user on the edit list does not also need to be on the view list —
    /// `canEdit` implies `canView` — so this removes them from `view` to keep the document
    /// honest about what it means.
    public mutating func grantEdit(to userID: String) {
        view.removeAll { $0 == userID }
        if !edit.contains(userID) { edit.append(userID) }
    }

    public mutating func grantView(to userID: String) {
        guard !edit.contains(userID) else { return }   // already implies view
        if !view.contains(userID) { view.append(userID) }
    }

    public mutating func revoke(_ userID: String) {
        edit.removeAll { $0 == userID }
        view.removeAll { $0 == userID }
    }

    /// Everyone named on either list, edit first.
    public var sharedWith: [String] { edit + view }

    var wireDictionary: [String: Any] { ["edit": edit, "view": view, "publicView": publicView] }
}

/// `{ acknowledged, insertedId }` from an insert, or `{ acknowledged, modifiedCount, … }`
/// from an update. Mongo's driver result, passed through by the server.
public struct WriteResult: Decodable, Sendable, Equatable {
    public var acknowledged: Bool
    /// Present on inserts (`insertNewTranscription`, `cloneTranscription`).
    public var insertedId: String?
    public var modifiedCount: Int?
    public var matchedCount: Int?
    public var deletedCount: Int?

    enum CodingKeys: String, CodingKey {
        case acknowledged, insertedId, modifiedCount, matchedCount, deletedCount
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        acknowledged = (try? c.decodeIfPresent(Bool.self, forKey: .acknowledged)) ?? true
        insertedId = try? c.decodeIfPresent(String.self, forKey: .insertedId)
        modifiedCount = try? c.decodeIfPresent(Int.self, forKey: .modifiedCount)
        matchedCount = try? c.decodeIfPresent(Int.self, forKey: .matchedCount)
        deletedCount = try? c.decodeIfPresent(Int.self, forKey: .deletedCount)
    }
}

extension IDTAPClient {

    // MARK: - creating

    /// Insert a new transcription from a Piece JSON document. The server stamps the owner
    /// from the session — a client-supplied `userID` is overwritten (server.ts:345), so
    /// there is nothing to spoof and nothing for the caller to fill in.
    /// Returns the new transcription's id.
    @discardableResult
    public func insertNewTranscription(pieceJSON: Data) async throws -> String {
        let data = try await transport.postJSON("/insertNewTranscription", body: pieceJSON)
        return try IDTAPClient.insertedID(from: data, route: "/insertNewTranscription")
    }

    /// Copy an existing transcription. The caller must be able to VIEW the original; the
    /// copy is owned by the caller (server.ts:1911-1935). Returns the new id.
    ///
    /// `legacyPermissions` is the old string field the server copies verbatim; `permissions`
    /// becomes the copy's `explicitPermissions` and defaults to private. It is always sent:
    /// the server only replaces `explicitPermissions` when the body carries one
    /// (server.ts:1929-1931) and otherwise the copy KEEPS THE ORIGINAL'S sharing — a clone
    /// of a public transcription would be public, with the source's editors still on it.
    /// The web app sends `{edit: [], view: [], publicView: false}` for the same reason. The
    /// display-name fields come from the signed-in user, because they are what the list
    /// projection reads back.
    @discardableResult
    public func cloneTranscription(id: String,
                                   title: String,
                                   legacyPermissions: String = "Private",
                                   permissions: PermissionsUpdate = .private) async throws -> String {
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        guard let me = currentUser else { throw IDTAPAPIError.notSignedIn }
        let body: [String: Any] = [
            "id": id,
            "title": title,
            "permissions": legacyPermissions,
            "name": me.name ?? "",
            "family_name": me.familyName ?? "",
            "given_name": me.givenName ?? "",
            "explicitPermissions": permissions.wireDictionary,
        ]
        let data = try await transport.postJSON("/cloneTranscription",
                                                body: try JSONSerialization.data(withJSONObject: body))
        return try IDTAPClient.insertedID(from: data, route: "/cloneTranscription")
    }

    // MARK: - editing metadata

    /// Rename. Requires edit, not ownership (server.ts:1455-1467).
    @discardableResult
    public func updateTranscriptionTitle(id: String, title: String) async throws -> WriteResult {
        try await postWrite("/updateTranscriptionTitle", ["id": id, "title": title])
    }

    /// Set the LEGACY `permissions` string ("Public" / "Publicly Editable" / "Private" / …).
    /// Owner-only. New code should prefer `updateTranscriptionVisibility`; this exists
    /// because the field is still what old documents and the web file manager use.
    @discardableResult
    public func updateTranscriptionPermissions(id: String, legacyPermissions: String) async throws -> WriteResult {
        try await postWrite("/updateTranscriptionPermissions", ["id": id, "permissions": legacyPermissions])
    }

    /// Set `explicitPermissions` — the current sharing model. Owner-only. This goes through
    /// `/updateVisibility`, NOT `/updateTranscriptionPermissions`: that route writes the
    /// legacy string field and would leave `explicitPermissions` untouched.
    @discardableResult
    public func updateTranscriptionVisibility(id: String, permissions: PermissionsUpdate) async throws -> WriteResult {
        try await postWrite("/updateVisibility", [
            "artifactType": "transcription",
            "_id": id,
            "explicitPermissions": permissions.wireDictionary,
        ])
    }

    /// Hand a transcription to another user. Owner-only. The server moves it between both
    /// users' `transcriptions` arrays, so `originalOwnerID` matters: get it wrong and the
    /// old owner keeps a dangling reference.
    @discardableResult
    public func updateTranscriptionOwner(transcriptionID: String,
                                         newOwnerID: String,
                                         originalOwnerID: String,
                                         name: String?,
                                         givenName: String?,
                                         familyName: String?) async throws -> WriteResult {
        try await postWrite("/updateTranscriptionOwner", [
            "transcriptionID": transcriptionID,
            "userID": newOwnerID,
            "originalOwnerID": originalOwnerID,
            "name": name ?? "",
            "given_name": givenName ?? "",
            "family_name": familyName ?? "",
        ])
    }

    // MARK: - deleting

    /// Delete a transcription. OWNER only — edit rights are not enough (server.ts:741-750).
    @discardableResult
    public func deleteTranscription(id: String) async throws -> WriteResult {
        let body = try JSONSerialization.data(withJSONObject: ["_id": id])
        let data = try await transport.deleteJSON("/oneTranscription", body: body)
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    /// Remove one saved display preset by its `uniqueId`.
    @discardableResult
    public func deleteDisplaySettings(uniqueId: String) async throws -> WriteResult {
        let body = try JSONSerialization.data(withJSONObject: ["uniqueId": uniqueId])
        let data = try await transport.deleteJSON("/deleteDisplaySettings", body: body)
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    // MARK: - plumbing

    func postWrite(_ path: String, _ body: [String: Any]) async throws -> WriteResult {
        let data = try await transport.postJSON(path, body: try JSONSerialization.data(withJSONObject: body))
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    /// Mongo serialises an inserted ObjectId as its hex string, so this is a plain `String`
    /// — but an empty or reshaped response would otherwise surface much later as a failed
    /// fetch of an id that was never read.
    static func insertedID(from data: Data, route: String) throws -> String {
        guard let result = try? IDTAPJSON.decoder().decode(WriteResult.self, from: data),
              let id = result.insertedId, !id.isEmpty else {
            throw IDTAPAPIError.decoding("\(route) returned no insertedId")
        }
        return id
    }
}
