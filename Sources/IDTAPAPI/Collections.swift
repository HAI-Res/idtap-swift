// Collections: user-made groupings of transcriptions, recordings and audio events
// (shared/types.ts CollectionType).
//
// Two routes to list them, and they answer different questions:
//   /getAllCollections     every collection in the database, unfiltered, signed in or not
//   /getEditableCollections the ones this user owns or is on the edit list of; [] signed out
// A "add this piece to…" menu wants the second. A browse view wants the first, with
// `canEdit` deciding what is actionable.
//
// A collection's `permissions` is the OBJECT shape (`{view, edit, publicView}`), not the
// legacy string that transcriptions carry — the same field name meaning two different
// things is why `PermissionsField` exists.

import Foundation

public struct CollectionSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    /// 'Pedagogical' | 'Research' | 'Appreciative' | 'Creative' | 'Other'
    public var purpose: String?
    public var description: String?
    public var userID: String?
    /// The owner's display name as stored on the collection.
    public var ownerName: String?
    public var color: String?
    public var dateCreated: Date?
    public var dateModified: Date?
    public var transcriptionIDs: [String]
    public var audioRecordingIDs: [String]
    public var audioEventIDs: [String]
    public var publicView: Bool
    public var canView: Bool
    public var canEdit: Bool

    public var transcriptionCount: Int { transcriptionIDs.count }
    public func contains(transcriptionID: String) -> Bool { transcriptionIDs.contains(transcriptionID) }

    public init(id: String, title: String, purpose: String? = nil, description: String? = nil,
                userID: String? = nil, ownerName: String? = nil, color: String? = nil,
                dateCreated: Date? = nil, dateModified: Date? = nil,
                transcriptionIDs: [String] = [], audioRecordingIDs: [String] = [],
                audioEventIDs: [String] = [], publicView: Bool = false,
                canView: Bool = false, canEdit: Bool = false) {
        self.id = id; self.title = title; self.purpose = purpose; self.description = description
        self.userID = userID; self.ownerName = ownerName; self.color = color
        self.dateCreated = dateCreated; self.dateModified = dateModified
        self.transcriptionIDs = transcriptionIDs; self.audioRecordingIDs = audioRecordingIDs
        self.audioEventIDs = audioEventIDs; self.publicView = publicView
        self.canView = canView; self.canEdit = canEdit
    }
}

struct CollectionDocument: Decodable, Permissioned {
    var id: String
    var title: String?
    var purpose: String?
    var summaryDescription: String?
    var userID: String?
    var userName: String?
    var color: String?
    var dateCreated: Date?
    var dateModified: Date?
    var transcriptionIDs: [String]
    var audioRecordingIDs: [String]
    var audioEventIDs: [String]
    var publicView: Bool
    var explicitPermissions: ExplicitPermissions?
    var permissions: PermissionsField

    enum CodingKeys: String, CodingKey {
        case id = "_id", title, purpose, description, userID, userName, color
        case dateCreated, dateModified, transcriptions, audioRecordings, audioEvents
        case permissions, explicitPermissions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        purpose = try? c.decodeIfPresent(String.self, forKey: .purpose)
        summaryDescription = try? c.decodeIfPresent(String.self, forKey: .description)
        userID = try? c.decodeIfPresent(String.self, forKey: .userID)
        userName = try? c.decodeIfPresent(String.self, forKey: .userName)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        dateCreated = try? c.decodeIfPresent(Date.self, forKey: .dateCreated)
        dateModified = try? c.decodeIfPresent(Date.self, forKey: .dateModified)
        transcriptionIDs = (try? c.decodeIfPresent([String].self, forKey: .transcriptions)) ?? []
        audioRecordingIDs = (try? c.decodeIfPresent([String].self, forKey: .audioRecordings)) ?? []
        audioEventIDs = (try? c.decodeIfPresent([String].self, forKey: .audioEvents)) ?? []
        explicitPermissions = try? c.decodeIfPresent(ExplicitPermissions.self, forKey: .explicitPermissions)
        permissions = (try? c.decodeIfPresent(PermissionsField.self, forKey: .permissions)) ?? .none

        // `permissions.publicView` on a collection is a real field (CollectionType) that
        // shared/authz.ts's canView does not consult — it only reads the view/edit lists.
        // Decoded separately so the UI can honour it; see `summary(actorID:)`.
        struct PublicViewProbe: Decodable { var publicView: Bool? }
        publicView = ((try? c.decodeIfPresent(PublicViewProbe.self, forKey: .permissions))??.publicView)
            ?? explicitPermissions?.publicView ?? false
    }

    func summary(actorID: String?) -> CollectionSummary {
        CollectionSummary(
            id: id,
            title: (title?.isEmpty == false ? title! : "Untitled collection"),
            purpose: purpose,
            description: summaryDescription,
            userID: userID,
            ownerName: userName,
            color: color,
            dateCreated: dateCreated,
            dateModified: dateModified,
            transcriptionIDs: transcriptionIDs,
            audioRecordingIDs: audioRecordingIDs,
            audioEventIDs: audioEventIDs,
            publicView: publicView,
            // `|| publicView` because authz.ts's canView ignores a collection's publicView
            // flag. Nothing on the server gates reading a collection anyway
            // (/getAllCollections is unfiltered), so this is a display hint and the more
            // useful reading of the field is the right one.
            canView: Authz.canView(self, actorID: actorID) || publicView,
            canEdit: Authz.canEdit(self, actorID: actorID)
        )
    }
}

/// The fields a caller may set when creating or editing a collection. The server owns
/// `userID`, `userName`, `dateCreated` and `dateModified` — it stamps them from the session
/// on create and refuses to reassign the owner on update — so they are not here.
public struct CollectionDraft: Sendable, Equatable {
    public var title: String?
    /// 'Pedagogical' | 'Research' | 'Appreciative' | 'Creative' | 'Other'
    public var purpose: String?
    public var description: String?
    public var color: String?
    /// Collections use the object shape, so `PermissionsUpdate` is the right type here —
    /// unlike a transcription, where the same field name holds a legacy string.
    public var permissions: PermissionsUpdate?
    public var transcriptionIDs: [String]?
    public var audioRecordingIDs: [String]?
    public var audioEventIDs: [String]?

    public init(title: String? = nil, purpose: String? = nil, description: String? = nil,
                color: String? = nil, permissions: PermissionsUpdate? = nil,
                transcriptionIDs: [String]? = nil, audioRecordingIDs: [String]? = nil,
                audioEventIDs: [String]? = nil) {
        self.title = title; self.purpose = purpose; self.description = description
        self.color = color; self.permissions = permissions
        self.transcriptionIDs = transcriptionIDs; self.audioRecordingIDs = audioRecordingIDs
        self.audioEventIDs = audioEventIDs
    }

    /// Only the fields that were set. `/updateCollection` `$set`s whatever it is given, so
    /// an unset field must not appear or it would blank the stored value.
    var wireDictionary: [String: Any] {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let purpose { body["purpose"] = purpose }
        if let description { body["description"] = description }
        if let color { body["color"] = color }
        if let permissions { body["permissions"] = permissions.wireDictionary }
        if let transcriptionIDs { body["transcriptions"] = transcriptionIDs }
        if let audioRecordingIDs { body["audioRecordings"] = audioRecordingIDs }
        if let audioEventIDs { body["audioEvents"] = audioEventIDs }
        return body
    }
}

extension IDTAPClient {
    /// Every collection in the database — the route applies no permission clause at all
    /// (server.ts:395-403). `canEdit` says which ones the caller can actually change.
    public func collections() async throws -> [CollectionSummary] {
        try await collectionSummaries(from: "/getAllCollections")
    }

    /// The collections this user owns or may edit; `[]` when signed out. This is the list
    /// an "add to collection" menu should offer.
    public func editableCollections() async throws -> [CollectionSummary] {
        try await collectionSummaries(from: "/getEditableCollections")
    }

    public func collectionsJSON() async throws -> Data {
        try await transport.get("/getAllCollections")
    }

    /// Add a transcription to a collection. Requires edit on the COLLECTION, not on the
    /// transcription. The server writes both sides of the link.
    @discardableResult
    public func addTranscription(_ transcriptionID: String, toCollection collectionID: String) async throws -> Data {
        try await transport.postJSON("/addTranscriptionToCollection",
                                     body: try JSONSerialization.data(withJSONObject: [
                                        "colID": collectionID, "transcriptionID": transcriptionID]))
    }

    @discardableResult
    public func removeTranscription(_ transcriptionID: String, fromCollection collectionID: String) async throws -> Data {
        try await transport.postJSON("/removeTranscriptionFromCollection",
                                     body: try JSONSerialization.data(withJSONObject: [
                                        "colID": collectionID, "transcriptionID": transcriptionID]))
    }

    // MARK: - creating and editing

    /// Create a collection. The server stamps owner, owner name and both dates from the
    /// session (server.ts:633-655). Returns the new collection's id.
    ///
    /// A new collection starts empty unless the draft names members; the arrays default to
    /// empty rather than being absent, because `$push` on a missing field is fine but
    /// reading one back as `nil` is a needless special case for the UI.
    @discardableResult
    public func createCollection(_ draft: CollectionDraft) async throws -> String {
        var body = draft.wireDictionary
        for key in ["transcriptions", "audioRecordings", "audioEvents"] where body[key] == nil {
            body[key] = [String]()
        }
        if body["permissions"] == nil { body["permissions"] = PermissionsUpdate.private.wireDictionary }
        let data = try await transport.postJSON("/createCollection",
                                                body: try JSONSerialization.data(withJSONObject: body))
        return try IDTAPClient.insertedID(from: data, route: "/createCollection")
    }

    /// Change a collection's fields. Requires EDIT. Only the draft's set fields are sent,
    /// because the server `$set`s the whole body — an unset field would blank the stored
    /// value. Owner reassignment is refused server-side and is not expressible here.
    @discardableResult
    public func updateCollection(id: String, changes: CollectionDraft) async throws -> WriteResult {
        var body = changes.wireDictionary
        body["_id"] = id
        return try await postWrite("/updateCollection", body)
    }

    /// Delete a collection. OWNER only — edit rights are not enough (server.ts:658-670).
    @discardableResult
    public func deleteCollection(id: String) async throws -> WriteResult {
        let body = try JSONSerialization.data(withJSONObject: ["_id": id])
        let data = try await transport.deleteJSON("/deleteCollection", body: body)
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    // MARK: - membership
    //
    // All four of these need EDIT on the collection, never on the thing being added, and
    // the server writes both sides of the link.

    @discardableResult
    public func addRecording(_ recordingID: String, toCollection collectionID: String) async throws -> Data {
        try await memberChange("/addRecordingToCollection", ["colID": collectionID, "recordingID": recordingID])
    }

    @discardableResult
    public func removeRecording(_ recordingID: String, fromCollection collectionID: String) async throws -> Data {
        try await memberChange("/removeRecordingFromCollection", ["colID": collectionID, "recordingID": recordingID])
    }

    @discardableResult
    public func addAudioEvent(_ audioEventID: String, toCollection collectionID: String) async throws -> Data {
        try await memberChange("/addAudioEventToCollection", ["colID": collectionID, "audioEventID": audioEventID])
    }

    @discardableResult
    public func removeAudioEvent(_ audioEventID: String, fromCollection collectionID: String) async throws -> Data {
        try await memberChange("/removeAudioEventFromCollection", ["colID": collectionID, "audioEventID": audioEventID])
    }

    private func memberChange(_ path: String, _ body: [String: Any]) async throws -> Data {
        try await transport.postJSON(path, body: try JSONSerialization.data(withJSONObject: body))
    }

    private func collectionSummaries(from path: String) async throws -> [CollectionSummary] {
        let data = try await transport.get(path)
        let docs = try IDTAPJSON.decoder().decode([CollectionDocument].self, from: data)
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        let actor = currentUser?.uid
        return docs.map { $0.summary(actorID: actor) }
    }
}
