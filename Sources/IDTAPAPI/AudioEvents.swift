// Audio events: the concert or album a recording belongs to, and the container the web
// app's "register a new recording" flow builds up.
//
// The flow, in the order the routes are meant to be called:
//   1. `initializeAudioEvent(name:eventType:)`   → an empty event, owned by the caller, and its id
//   2. `uploadRecording(… .addToExisting(audioEventID: id, trackIndex: 0))`  (see Upload.swift;
//      `uploadRecordingToNewAudioEvent` does 1 and 2 together)
//   3. `saveAudioMetadata(id:updates:addMusicians:)` for the event's own fields
//   4. `updateAudioRecording(…)` and `updateSaEstimate(…)` per track
//   5. `cleanEmptyAudioEvent(id:)` if the user backs out before step 2
//
// Step 1 is not optional. The server's upload route has an `audioEventType: 'create'` that
// reads as "make the event for me", but it never writes a `userID`, so an event that comes
// into being that way has no owner — and the route 404s after writing it (Upload.swift
// header). Every event this client creates goes through `/initializeAudioEvent`.
//
// An event's `recordings` is an OBJECT keyed by track index ("0", "1", …), not an array,
// and the same recording exists twice: once nested here and once as its own audioRecordings
// document. Several routes write both copies, which is why they want `ae_id` and
// `parentTrackNum` alongside the recording's own id.

import Foundation

public struct RecordingDate: Codable, Sendable, Equatable {
    public var year: Int?
    public var month: String?
    public var day: Int?
    public init(year: Int? = nil, month: String? = nil, day: Int? = nil) {
        self.year = year; self.month = month; self.day = day
    }
    /// Numbers and strings both appear in the wild for every field here.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = IDTAPJSON.looseInt(in: c, forKey: .year)
        day = IDTAPJSON.looseInt(in: c, forKey: .day)
        if let m = try? c.decodeIfPresent(String.self, forKey: .month) { month = m }
        else if let n = IDTAPJSON.looseInt(in: c, forKey: .month) { month = String(n) }
        else { month = nil }
    }
    public var isEmpty: Bool { year == nil && month == nil && day == nil }
}

public struct RecordingLocation: Codable, Sendable, Equatable {
    public var continent: String?
    public var country: String?
    public var city: String?
    public init(continent: String? = nil, country: String? = nil, city: String? = nil) {
        self.continent = continent; self.country = country; self.city = city
    }
    public var isEmpty: Bool { continent == nil && country == nil && city == nil }
    /// City, country — what a list row shows.
    public var displayString: String {
        [city, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A track's address inside its audio event: the event id and the track index that keys the
/// event's `recordings` object. The two only make sense together — the server builds the
/// Mongo path `recordings.<trackIndex>.<field>` from them, and a missing index would be
/// spelled `recordings.undefined`.
public struct AudioEventTrack: Sendable, Equatable, Hashable {
    public var audioEventID: String
    public var trackIndex: Int
    public init(audioEventID: String, trackIndex: Int) {
        self.audioEventID = audioEventID; self.trackIndex = trackIndex
    }
}

/// One track inside an audio event. Half-registered tracks are normal here: the event is
/// created before anything is uploaded, so `audioFileID` can be absent.
public struct AudioEventRecording: Codable, Sendable, Identifiable, Equatable {
    public var trackIndex: Int
    public var audioFileID: String?
    public var id: String { audioFileID ?? "track-\(trackIndex)" }
    public var title: String?
    public var duration: Double?
    public var musicians: [RecordingMusician]
    public var raagNames: [String]
    public var saEstimate: Double?
    public var saVerified: Bool
    public var octOffset: Double?
    public var date: RecordingDate?
    public var location: RecordingLocation?

    public var soloist: RecordingMusician? { musicians.first(where: \.isSoloist) }
    /// True once a file has actually been uploaded against this track.
    public var hasAudio: Bool { audioFileID?.isEmpty == false }
}

public struct AudioEventSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    /// The document's field is literally `"event type"`, with the space.
    public var eventType: String?
    public var userID: String?
    /// Sorted by track index, which is the object key on the wire.
    public var recordings: [AudioEventRecording]
    public var canView: Bool
    public var canEdit: Bool
    public var isOwner: Bool

    public var trackCount: Int { recordings.count }
    public func recording(atTrack index: Int) -> AudioEventRecording? {
        recordings.first { $0.trackIndex == index }
    }
    /// The next free track index, for adding a track to an existing event.
    public var nextTrackIndex: Int { (recordings.map(\.trackIndex).max() ?? -1) + 1 }
}

struct AudioEventDocument: Decodable, Permissioned {
    var id: String
    var name: String?
    var eventType: String?
    var userID: String?
    var recordings: [AudioEventRecording]
    var explicitPermissions: ExplicitPermissions?
    var permissions: PermissionsField

    enum CodingKeys: String, CodingKey {
        case _id, name, userID, recordings, explicitPermissions, permissions
        case eventType = "event type"
    }

    /// One nested track. Note `audioFileId`, not `_id` — the same recording's own document
    /// uses `_id`, so neither decoder can be reused for the other.
    struct Nested: Decodable {
        var audioFileId: String?
        var title: String?
        var duration: Double?
        var musicians: [RecordingMusician]
        var raagNames: [String]
        var saEstimate: Double?
        var saVerified: Bool
        var octOffset: Double?
        var date: RecordingDate?
        var location: RecordingLocation?

        enum CodingKeys: String, CodingKey {
            case audioFileId, title, duration, musicians, raags, saEstimate, saVerified
            case octOffset, date, location
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            audioFileId = try? c.decodeIfPresent(String.self, forKey: .audioFileId)
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
            saEstimate = try? c.decodeIfPresent(Double.self, forKey: .saEstimate)
            saVerified = ((try? c.decodeIfPresent(Bool.self, forKey: .saVerified)) ?? nil) ?? false
            octOffset = try? c.decodeIfPresent(Double.self, forKey: .octOffset)
            // `{}` is what initializeAudioEvent and newUploadFile write, so an empty object
            // has to mean "not filled in yet" rather than a decoding failure.
            let d = try? c.decodeIfPresent(RecordingDate.self, forKey: .date)
            date = (d?.isEmpty == false) ? d : nil
            let l = try? c.decodeIfPresent(RecordingLocation.self, forKey: .location)
            location = (l?.isEmpty == false) ? l : nil
            musicians = MusicianTable.people(in: c, forKey: .musicians)
            raagNames = MusicianTable.raagNames(in: c, forKey: .raags)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: ._id)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        eventType = try? c.decodeIfPresent(String.self, forKey: .eventType)
        userID = try? c.decodeIfPresent(String.self, forKey: .userID)
        explicitPermissions = try? c.decodeIfPresent(ExplicitPermissions.self, forKey: .explicitPermissions)
        permissions = (try? c.decodeIfPresent(PermissionsField.self, forKey: .permissions)) ?? .none

        // `recordings` is keyed by track index as a string, so the order of the object's
        // keys is not the track order — sort numerically, not lexically, or track 10 lands
        // between 1 and 2.
        let table = (try? c.decodeIfPresent([String: Nested].self, forKey: .recordings)) ?? [:]
        recordings = table.compactMap { key, value -> AudioEventRecording? in
            guard let index = Int(key) else { return nil }
            return AudioEventRecording(trackIndex: index, audioFileID: value.audioFileId,
                                       title: value.title, duration: value.duration,
                                       musicians: value.musicians, raagNames: value.raagNames,
                                       saEstimate: value.saEstimate, saVerified: value.saVerified,
                                       octOffset: value.octOffset, date: value.date,
                                       location: value.location)
        }.sorted { $0.trackIndex < $1.trackIndex }
    }

    func summary(actorID: String?) -> AudioEventSummary {
        AudioEventSummary(id: id,
                          name: (name?.isEmpty == false ? name! : "Untitled event"),
                          eventType: eventType,
                          userID: userID,
                          recordings: recordings,
                          canView: Authz.canView(self, actorID: actorID),
                          canEdit: Authz.canEdit(self, actorID: actorID),
                          isOwner: Authz.isOwner(self, actorID: actorID))
    }
}

extension IDTAPClient {

    // MARK: - reading

    /// Every audio event, name-sorted by the server. Unfiltered — it applies no permission
    /// clause — so `canView` marks what the per-item routes will actually serve.
    public func audioEvents() async throws -> [AudioEventSummary] {
        let data = try await audioEventsJSON()
        let docs = try IDTAPJSON.decoder().decode([AudioEventDocument].self, from: data)
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        let actor = currentUser?.uid
        return docs.map { $0.summary(actorID: actor) }
    }

    public func audioEventsJSON() async throws -> Data {
        try await transport.get("/getAllAudioEventMetadata")
    }

    // MARK: - the registration flow

    /// Create an empty audio event and return its id. The server owns the rest: the event
    /// is stamped with the caller as owner and made publicly viewable
    /// (`permissions: "Public"`, `explicitPermissions.publicView: true`, server.ts:1243-1270).
    @discardableResult
    public func initializeAudioEvent(name: String? = nil, eventType: String? = nil) async throws -> String {
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let eventType { body["eventType"] = eventType }
        let data = try await transport.postJSON("/initializeAudioEvent",
                                                body: try JSONSerialization.data(withJSONObject: body))
        return try IDTAPClient.insertedID(from: data, route: "/initializeAudioEvent")
    }

    /// Write an audio event's own fields. Requires EDIT on the event when it exists — and
    /// note the route UPSERTS, so an id that is not there creates a document rather than
    /// 404ing. **An upserted event has no owner**: the server `$set`s `updates` verbatim and
    /// stamps nothing else (server.ts:1291-1301), so a document created this way has no
    /// `userID`, no `permissions`, and nobody — including the caller — will ever pass
    /// `canEdit` on it again. Only ever pass an id that came back from
    /// `initializeAudioEvent` or `audioEvents()`.
    ///
    /// `updates` is a raw JSON object of dotted-or-nested Mongo paths (the server `$set`s it
    /// verbatim), so `recordings.0.musicians` is expressible. `addMusicians` are inserted
    /// into the musicians catalogue in the same call; it must be present, because the server
    /// reads `.length` on it without a guard and a missing value is a 500.
    ///
    /// There is no `/updateAudioEvent` on the server — this is that route.
    @discardableResult
    public func saveAudioMetadata(id: String,
                                  updates: Data,
                                  addMusicians: [MusicianDraft] = []) async throws -> Data {
        guard let updateObject = try? JSONSerialization.jsonObject(with: updates) as? [String: Any] else {
            throw IDTAPAPIError.decoding("audio-event updates payload is not a JSON object")
        }
        let body: [String: Any] = [
            "_id": id,
            "updates": updateObject,
            "addMusicians": addMusicians.map(\.wireDictionary),
        ]
        return try await transport.postJSON("/saveAudioMetadata",
                                            body: try JSONSerialization.data(withJSONObject: body))
    }

    /// Update one recording's own document, and — when `track` is given — the copy nested
    /// inside its audio event. A recording that belongs to an event should always pass its
    /// track, or the two copies drift. Requires EDIT on the recording.
    ///
    /// The event id and the track index travel as one value because the server needs both:
    /// it writes `recordings.<parentTrackNum>.<field>` on the event and does not check that
    /// the index was sent (server.ts:1431-1444). The web client throws when `ae_id` arrives
    /// without `parentTrackNum`; a defaulted index here would silently overwrite track 0.
    @discardableResult
    public func updateAudioRecording(id: String,
                                     updates: Data,
                                     track: AudioEventTrack? = nil) async throws -> WriteResult {
        guard let updateObject = try? JSONSerialization.jsonObject(with: updates) as? [String: Any] else {
            throw IDTAPAPIError.decoding("recording updates payload is not a JSON object")
        }
        var body: [String: Any] = ["_id": id, "updates": updateObject]
        if let track {
            body["ae_id"] = track.audioEventID
            body["parentTrackNum"] = track.trackIndex
        }
        return try await postWrite("/updateAudioRecording", body)
    }

    /// Set the tonic estimate for one track. Requires EDIT on the AUDIO EVENT — not on the
    /// recording — and writes both copies, so it needs the event id and the track index as
    /// well as the recording id.
    ///
    /// Correcting sa is the usual reason to re-run `makeSpectrograms`: the spectrogram's
    /// axis is drawn relative to it.
    @discardableResult
    public func updateSaEstimate(audioEventID: String,
                                 trackIndex: Int,
                                 recordingID: String,
                                 saEstimate: Double,
                                 verified: Bool,
                                 octaveOffset: Double = 0) async throws -> WriteResult {
        try await postWrite("/updateSaEstimate", [
            "aeID": audioEventID,
            "recIdx": trackIndex,
            "recID": recordingID,
            "saEstimate": saEstimate,
            "verified": verified,
            "octOffset": octaveOffset,
        ])
    }

    // MARK: - deleting

    /// Delete one recording. OWNER only. The server also removes it from its audio event and
    /// renumbers the remaining tracks, so cached track indices are stale afterwards.
    @discardableResult
    public func deleteRecording(id: String) async throws -> WriteResult {
        let body = try JSONSerialization.data(withJSONObject: ["_id": id])
        let data = try await transport.deleteJSON("/deleteRecording", body: body)
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    /// Delete an audio event AND every recording in it, including the media files on disk.
    /// OWNER only. There is no undo.
    @discardableResult
    public func deleteAudioEvent(id: String) async throws -> WriteResult {
        let body = try JSONSerialization.data(withJSONObject: ["_id": id])
        let data = try await transport.deleteJSON("/deleteAudioEvent", body: body)
        return try IDTAPJSON.decoder().decode(WriteResult.self, from: data)
    }

    /// Drop an audio event that was initialised and then abandoned — the "user backed out of
    /// the upload form" case.
    ///
    /// Returns true if the server deleted it. **The route only answers when it deletes**: it
    /// has no `else` branch (server.ts:1273-1288), so a document it considers non-empty
    /// leaves the request hanging until the server's own 10-minute timeout. That is why this
    /// takes a short timeout and reads a timeout as "not empty, nothing done" rather than as
    /// a failure. Do not raise `timeout` expecting better information; there is none to get.
    @discardableResult
    public func cleanEmptyAudioEvent(id: String, timeout: TimeInterval = 10) async -> Bool {
        do {
            let body = try JSONSerialization.data(withJSONObject: ["_id": id])
            let request = transport.makeRequest("DELETE", path: "/cleanEmptyDoc", body: body, timeout: timeout)
            let (data, http) = try await transport.send(request)
            guard (200..<300).contains(http.statusCode) else { return false }
            let result = try? IDTAPJSON.decoder().decode(WriteResult.self, from: data)
            return (result?.deletedCount ?? 0) > 0
        } catch {
            // A timeout here is the documented non-answer, not an error worth propagating.
            return false
        }
    }
}
