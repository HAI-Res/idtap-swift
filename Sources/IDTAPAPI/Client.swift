// IDTAPAPI — STUB SURFACE. The IDTAPAPI worker fills this in.
//
// Contract with the integrator (see docs/briefs/api.md): the client returns raw JSON `Data` for
// model documents so IDTAPCore can decode them; it returns typed summaries for lists. Media is
// downloaded once into a cache keyed by audio ID.

import Foundation

public struct TranscriptionSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var audioID: String?
    public var instrumentation: [String]
    public var ragaName: String?
    public var userID: String?
    public var dateModified: Date?
    public var canEdit: Bool
    public init(id: String, title: String, audioID: String?, instrumentation: [String], ragaName: String?, userID: String?, dateModified: Date?, canEdit: Bool) {
        self.id = id; self.title = title; self.audioID = audioID; self.instrumentation = instrumentation
        self.ragaName = ragaName; self.userID = userID; self.dateModified = dateModified; self.canEdit = canEdit
    }
}

public struct SessionUser: Codable, Sendable, Equatable {
    public var uid: String
    public var email: String?
    public var name: String?
    public init(uid: String, email: String?, name: String?) { self.uid = uid; self.email = email; self.name = name }
}

public struct MediaBundle: Sendable, Equatable {
    public var audioURL: URL            // local file, .opus (or .wav/.mp3 fallback)
    public var specDataURL: URL?        // spec_data.gz (gzip of uint8 matrix)
    public var specShapeURL: URL?       // spec_shape.json {"shape":[rows, cols]}
    public var melographURL: URL?       // melograph JSON
    public init(audioURL: URL, specDataURL: URL?, specShapeURL: URL?, melographURL: URL?) {
        self.audioURL = audioURL; self.specDataURL = specDataURL; self.specShapeURL = specShapeURL; self.melographURL = melographURL
    }
}

public protocol IDTAPClientProtocol: AnyObject {
    var baseURL: URL { get }
    var currentUser: SessionUser? { get }
    func signIn() async throws -> SessionUser
    func signOut() async
    func transcriptions() async throws -> [TranscriptionSummary]
    /// Raw transcription document JSON (the Piece wire shape, contract-conformant).
    func transcriptionJSON(id: String) async throws -> Data
    /// Raw raga rule set JSON for `name` (what the web editor grafts before Piece.fromJSON).
    func ragaRulesJSON(name: String) async throws -> Data
    /// Raw audioRecordings document JSON.
    func audioRecordingJSON(id: String) async throws -> Data
    func media(audioID: String, progress: ((Double) -> Void)?) async throws -> MediaBundle
}

public final class IDTAPClient: IDTAPClientProtocol {
    public let baseURL: URL
    public private(set) var currentUser: SessionUser?
    public init(baseURL: URL = URL(string: "https://swara.studio")!) { self.baseURL = baseURL }
    public func signIn() async throws -> SessionUser { throw IDTAPAPIError.notImplemented("signIn") }
    public func signOut() async {}
    public func transcriptions() async throws -> [TranscriptionSummary] { throw IDTAPAPIError.notImplemented("transcriptions") }
    public func transcriptionJSON(id: String) async throws -> Data { throw IDTAPAPIError.notImplemented("transcriptionJSON") }
    public func ragaRulesJSON(name: String) async throws -> Data { throw IDTAPAPIError.notImplemented("ragaRulesJSON") }
    public func audioRecordingJSON(id: String) async throws -> Data { throw IDTAPAPIError.notImplemented("audioRecordingJSON") }
    public func media(audioID: String, progress: ((Double) -> Void)?) async throws -> MediaBundle { throw IDTAPAPIError.notImplemented("media") }
}

public enum IDTAPAPIError: Error {
    case notImplemented(String)
    case http(Int, String)
    case notSignedIn
    case decoding(String)
}
