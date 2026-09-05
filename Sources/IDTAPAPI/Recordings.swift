// The audio recordings catalogue, and the transcriptions made against one recording.
//
// `/getAllAudioRecordingMetadata` is the library's other axis: transcriptions are what
// people wrote, recordings are what they wrote about. The app needs it to open a recording
// that has no transcription yet, and to show what a piece is a transcription *of*.
//
// Note the route is unfiltered — it projects every recording in the collection, with no
// permission clause (server.ts:561-588). `canView`/`canEdit` are computed here so the UI
// can grey out what it cannot open; the enforcement is on `/getAudioRecording`, which does
// check (server.ts:1229-1241).

import Foundation

public struct RecordingMusician: Codable, Sendable, Equatable {
    public var name: String
    public var instrument: String?
    public var role: String?
    public var gharana: String?
    public var isSoloist: Bool { role == "Soloist" }
    public init(name: String, instrument: String? = nil, role: String? = nil, gharana: String? = nil) {
        self.name = name; self.instrument = instrument; self.role = role; self.gharana = gharana
    }
}

public struct RecordingSummary: Codable, Sendable, Identifiable, Equatable {
    /// `_id` — this is the `audioID` everything else keys on (media paths, transcriptions).
    public var id: String
    public var title: String
    public var duration: Double?
    /// Soloist first, then the rest in the order the document lists them.
    public var musicians: [RecordingMusician]
    public var raagNames: [String]
    public var soloist: String?
    public var soloInstrument: String?
    public var year: Int?
    /// The album / concert this track belongs to.
    public var parentTitle: String?
    public var parentTrackNumber: String?
    public var parentID: String?
    public var fileNumber: Int?
    /// Sa in Hz, and whether a human has confirmed it. An unverified estimate is worth
    /// flagging in the UI: the whole transcription hangs off it.
    public var saEstimate: Double?
    public var saVerified: Bool
    public var octOffset: Double?
    public var fundamental: Double?
    public var userID: String?
    public var canView: Bool
    public var canEdit: Bool

    public init(id: String, title: String, duration: Double? = nil,
                musicians: [RecordingMusician] = [], raagNames: [String] = [],
                soloist: String? = nil, soloInstrument: String? = nil, year: Int? = nil,
                parentTitle: String? = nil, parentTrackNumber: String? = nil, parentID: String? = nil,
                fileNumber: Int? = nil, saEstimate: Double? = nil, saVerified: Bool = false,
                octOffset: Double? = nil, fundamental: Double? = nil, userID: String? = nil,
                canView: Bool = true, canEdit: Bool = false) {
        self.id = id; self.title = title; self.duration = duration; self.musicians = musicians
        self.raagNames = raagNames; self.soloist = soloist; self.soloInstrument = soloInstrument
        self.year = year; self.parentTitle = parentTitle; self.parentTrackNumber = parentTrackNumber
        self.parentID = parentID; self.fileNumber = fileNumber; self.saEstimate = saEstimate
        self.saVerified = saVerified; self.octOffset = octOffset; self.fundamental = fundamental
        self.userID = userID; self.canView = canView; self.canEdit = canEdit
    }
}

/// One entry of the `/getAllAudioRecordingMetadata` projection (server.ts:562-580).
struct RecordingDocument: Decodable, Permissioned {
    var id: String
    var title: String?
    var duration: Double?
    var musicians: [RecordingMusician]
    var raagNames: [String]
    var year: Int?
    var parentID: String?
    var parentTitle: String?
    var parentTrackNumber: String?
    var fileNumber: Int?
    var saEstimate: Double?
    var saVerified: Bool
    var octOffset: Double?
    var fundamental: Double?
    var userID: String?
    var explicitPermissions: ExplicitPermissions?
    /// The projection does not include `permissions`, so the legacy string never applies here.
    var permissions: PermissionsField = .none

    enum CodingKeys: String, CodingKey {
        case id = "_id", title, duration, musicians, raags, year, parentID, parentTitle
        case parentTrackNumber, fileNumber, saEstimate, saVerified, octOffset, fundamental
        case userID, explicitPermissions, performers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        parentID = try? c.decodeIfPresent(String.self, forKey: .parentID)
        parentTitle = try? c.decodeIfPresent(String.self, forKey: .parentTitle)
        // trackNumber is a string in RecType but a number in some documents
        if let s = try? c.decodeIfPresent(String.self, forKey: .parentTrackNumber) {
            parentTrackNumber = s
        } else if let n = try? c.decodeIfPresent(Int.self, forKey: .parentTrackNumber) {
            parentTrackNumber = String(n)
        } else {
            parentTrackNumber = nil
        }
        fileNumber = try? c.decodeIfPresent(Int.self, forKey: .fileNumber)
        // `year` is a number on the record but a string inside the nested date object, and
        // documents disagree about which shape reached the top level.
        if let n = try? c.decodeIfPresent(Int.self, forKey: .year) {
            year = n
        } else if let s = try? c.decodeIfPresent(String.self, forKey: .year) {
            year = Int(s)
        } else {
            year = nil
        }
        saEstimate = try? c.decodeIfPresent(Double.self, forKey: .saEstimate)
        saVerified = (try? c.decodeIfPresent(Bool.self, forKey: .saVerified)) ?? false
        octOffset = try? c.decodeIfPresent(Double.self, forKey: .octOffset)
        fundamental = try? c.decodeIfPresent(Double.self, forKey: .fundamental)
        userID = try? c.decodeIfPresent(String.self, forKey: .userID)
        explicitPermissions = try? c.decodeIfPresent(ExplicitPermissions.self, forKey: .explicitPermissions)

        // `musicians` and `raags` are dictionaries keyed by name, not arrays.
        var people = MusicianTable.people(in: c, forKey: .musicians)
        // Legacy documents carry only a `performers` array of names; the web player falls
        // back to the musicians keys, so the two are the same list from opposite directions.
        if people.isEmpty, let names = try? c.decodeIfPresent([String].self, forKey: .performers) {
            people = names.map { RecordingMusician(name: $0) }
        }
        musicians = people
        raagNames = MusicianTable.raagNames(in: c, forKey: .raags)
    }

    func summary(actorID: String?) -> RecordingSummary {
        let soloist = musicians.first(where: \.isSoloist)
        let name = title?.isEmpty == false ? title!
            : (parentTitle?.isEmpty == false ? parentTitle! : "Untitled")
        return RecordingSummary(
            id: id, title: name, duration: duration, musicians: musicians, raagNames: raagNames,
            soloist: soloist?.name, soloInstrument: soloist?.instrument, year: year,
            parentTitle: parentTitle, parentTrackNumber: parentTrackNumber, parentID: parentID,
            fileNumber: fileNumber, saEstimate: saEstimate, saVerified: saVerified,
            octOffset: octOffset, fundamental: fundamental, userID: userID,
            canView: Authz.canView(self, actorID: actorID),
            canEdit: Authz.canEdit(self, actorID: actorID)
        )
    }
}

extension IDTAPClient {
    /// Every audio recording's metadata. The route is unfiltered, so expect the whole
    /// collection; `canView` says which of them `/getAudioRecording` will actually serve.
    public func audioRecordings() async throws -> [RecordingSummary] {
        let data = try await audioRecordingsJSON()
        let docs = try IDTAPJSON.decoder().decode([RecordingDocument].self, from: data)
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        let actor = currentUser?.uid
        return docs.map { $0.summary(actorID: actor) }
    }

    /// Raw `/getAllAudioRecordingMetadata` array.
    public func audioRecordingsJSON() async throws -> Data {
        try await transport.get("/getAllAudioRecordingMetadata")
    }

    /// The transcriptions made against one recording. Same projection as
    /// `/getAllTranscriptions` minus soloist/soloInstrument, and the server already filters
    /// to what the caller may see (owner or legacy-public — note it does NOT honour
    /// explicitPermissions, server.ts:496-506).
    public func transcriptionsOfRecording(audioID: String) async throws -> [TranscriptionSummary] {
        // Plain string here, unlike /getAllTranscriptions — this route reads req.query
        // directly rather than JSON.parsing it.
        let data = try await transport.get("/getAllTranscriptionsOfAudioFile",
                                           query: [URLQueryItem(name: "audioID", value: audioID)])
        let docs = try IDTAPJSON.decoder().decode([TranscriptionDocument].self, from: data)
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        let actor = currentUser?.uid
        return docs.map { $0.summary(actorID: actor) }
    }
}

/// `musicians` and `raags` are objects keyed by name, in both the audioRecordings documents
/// and the recordings nested inside an audio event. Decoded in one place so the
/// soloist-first ordering cannot drift between the two.
enum MusicianTable {
    struct Entry: Decodable { var instrument: String?; var role: String?; var gharana: String? }
    /// Ordered soloist first, then by name — it is what a list row leads with.
    static func people<K: CodingKey>(in container: KeyedDecodingContainer<K>, forKey key: K) -> [RecordingMusician] {
        let entries = ((try? container.decodeIfPresent([String: Entry].self, forKey: key)) ?? [:]) ?? [:]
        let people = entries.map {
            RecordingMusician(name: $0.key, instrument: $0.value.instrument,
                              role: $0.value.role, gharana: $0.value.gharana)
        }.sorted { $0.name < $1.name }
        return people.filter(\.isSoloist) + people.filter { !$0.isSoloist }
    }

    struct AnyRaag: Decodable { init(from decoder: Decoder) throws {} }
    static func raagNames<K: CodingKey>(in container: KeyedDecodingContainer<K>, forKey key: K) -> [String] {
        let raags = ((try? container.decodeIfPresent([String: AnyRaag].self, forKey: key)) ?? [:]) ?? [:]
        return raags.keys.sorted()
    }
}
