// Wire shapes for the two documents this package decodes itself. Everything else
// (transcriptions, raga rules, recordings) is handed to IDTAPCore as raw `Data`, because
// the contract fixtures are the authority on those and a second decoder here would just
// be a second thing to drift.

import Foundation

/// One entry of the `/getAllTranscriptions` projection (server.ts:441-458).
/// Nothing is required except `_id`: the collection has documents going back years.
public struct TranscriptionDocument: Decodable, Permissioned {
    public var id: String
    public var title: String?
    public var dateCreated: Date?
    public var dateModified: Date?
    public var durTot: Double?
    public var ragaName: String?
    public var userID: String?
    public var audioID: String?
    public var instrumentation: [String]
    public var explicitPermissions: ExplicitPermissions?
    public var permissions: PermissionsField
    public var soloist: String?
    public var soloInstrument: String?
    /// The owner's display name, assembled the way the web table does it.
    public var ownerName: String?
    public var location: String?

    enum CodingKeys: String, CodingKey {
        case id = "_id", title, dateCreated, dateModified, durTot, raga, userID, audioID
        case instrumentation, explicitPermissions, permissions, soloist, soloInstrument
        case name, family_name, given_name, location
    }
    struct Raga: Decodable { var name: String? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        dateCreated = try? c.decodeIfPresent(Date.self, forKey: .dateCreated)
        dateModified = try? c.decodeIfPresent(Date.self, forKey: .dateModified)
        durTot = try? c.decodeIfPresent(Double.self, forKey: .durTot)
        ragaName = (try? c.decodeIfPresent(Raga.self, forKey: .raga))?.name
        userID = try? c.decodeIfPresent(String.self, forKey: .userID)
        audioID = try? c.decodeIfPresent(String.self, forKey: .audioID)
        // `instrumentation` is an array today but a bare string in the oldest documents.
        if let list = try? c.decodeIfPresent([String].self, forKey: .instrumentation) {
            instrumentation = list
        } else if let one = try? c.decodeIfPresent(String.self, forKey: .instrumentation) {
            instrumentation = [one]
        } else {
            instrumentation = []
        }
        explicitPermissions = try? c.decodeIfPresent(ExplicitPermissions.self, forKey: .explicitPermissions)
        permissions = (try? c.decodeIfPresent(PermissionsField.self, forKey: .permissions)) ?? .none
        soloist = try? c.decodeIfPresent(String.self, forKey: .soloist)
        soloInstrument = try? c.decodeIfPresent(String.self, forKey: .soloInstrument)
        location = try? c.decodeIfPresent(String.self, forKey: .location)

        let given = (try? c.decodeIfPresent(String.self, forKey: .given_name)) ?? ""
        let family = (try? c.decodeIfPresent(String.self, forKey: .family_name)) ?? ""
        let full = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        let assembled = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
        ownerName = assembled.isEmpty ? (full.isEmpty ? nil : full) : assembled
    }

    public func summary(actorID: String?) -> TranscriptionSummary {
        TranscriptionSummary(
            id: id,
            title: (title?.isEmpty == false ? title! : "Untitled"),
            audioID: audioID,
            instrumentation: instrumentation,
            ragaName: ragaName,
            userID: userID,
            dateModified: dateModified,
            canEdit: Authz.canEdit(self, actorID: actorID),
            canView: Authz.canView(self, actorID: actorID),
            dateCreated: dateCreated,
            durTot: durTot,
            ownerName: ownerName,
            soloist: soloist,
            soloInstrument: soloInstrument,
            location: location
        )
    }
}

/// Mongo dates come back from `res.json` as ISO 8601 strings with milliseconds; a few old
/// documents carry an epoch number instead. Both are accepted, neither is fatal.
public enum IDTAPJSON {
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) {
                if let date = fractionalISO.date(from: s) ?? plainISO.date(from: s) { return date }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "unparsable date \(s)")
            }
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSince1970: n / 1000) }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "unparsable date")
        }
        return d
    }
    static let fractionalISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    /// A field that is a number in some documents and a string in others — which is most
    /// of the hand-entered metadata (`year`, `day`, track numbers).
    static func looseInt<K: CodingKey>(in container: KeyedDecodingContainer<K>, forKey key: K) -> Int? {
        if let n = try? container.decodeIfPresent(Int.self, forKey: key) { return n }
        if let d = try? container.decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        if let s = try? container.decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }

    static let plainISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// `{ token, user }` from `/session/desktop/exchange`.
struct DesktopExchangeResponse: Decodable {
    var token: String
    var user: SessionUser?
}
