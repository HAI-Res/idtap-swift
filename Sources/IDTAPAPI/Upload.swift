// Uploading a recording, and the visualisation jobs that follow it.
//
// `/newUploadFile` is a multipart form: the audio under the field name `audioFile`, plus
// `audioEventType` and — only when attaching to an event — `audioEventID` and `recIdx`. The
// server writes an audioRecordings document, moves the file into place, runs
// `process_audio.py`, and only THEN answers — so this is a request that can legitimately
// take many minutes and must not inherit the one-minute default timeout.
//
// Two of the server's three `audioEventType` values are usable from here:
//
// - `add` attaches to an EXISTING event (`.addToExisting`). The server checks EDIT on it.
// - `none` uploads with no event (`.standalone`). The form must then carry NO `audioEventID`
//   and NO `recIdx`: server.ts:2141 passes whatever it got straight to `process_audio.py`,
//   whose only guard is the literal string `'undefined'` (python/process_audio.py:61) — that
//   is what an omitted form field becomes. Any other value makes the script upsert an
//   audioEvents document with no owner, and the recording gets that as its `parentID`.
// - `create` is NOT exposed. It looks like "upsert a new event owned by me" but is not:
//   the `$set` (server.ts:2076-2085) never writes `userID`, and `returnOriginal: false`
//   is not an option the mongodb 5.x driver knows (it became `returnDocument`), so an
//   upsert that inserts returns the pre-image — null — and the route answers 404 AFTER
//   having written an ownerless event. It only "works" when the event already exists,
//   which is why the web app calls `/initializeAudioEvent` first and `create` is then just
//   `add` without the permission check. `uploadRecordingToNewAudioEvent` does the same two
//   steps explicitly and uses `add`.
//
// The body is streamed from a temp file rather than assembled in memory: a concert
// recording is hundreds of megabytes, and `Data(contentsOf:)` on one is how an iPad gets
// jetsammed.

import Foundation

public enum AudioEventAttachment: Sendable, Equatable {
    /// Attach to an existing audio event as track `trackIndex`. Requires EDIT on that event
    /// (server.ts:2069-2073). For a brand-new event, call `initializeAudioEvent` first — or
    /// use `uploadRecordingToNewAudioEvent`, which does both.
    case addToExisting(audioEventID: String, trackIndex: Int)
    /// Upload with no audio event at all — the server skips the event bookkeeping entirely.
    /// Carries no id on purpose: sending one would make `process_audio.py` upsert a phantom
    /// event (see the file header).
    case standalone

    /// The form fields other than the file itself. `.standalone` sends the type and
    /// nothing else — the absence of `audioEventID` / `recIdx` is load-bearing.
    var formFields: [String: String] {
        switch self {
        case .addToExisting(let id, let track):
            return ["audioEventID": id, "recIdx": String(track), "audioEventType": "add"]
        case .standalone:
            return ["audioEventType": "none"]
        }
    }
}

/// What `/newUploadFile` answers on success.
public struct UploadedRecording: Sendable, Equatable {
    /// The new recording's id — the `audioID` every media path and transcription keys on.
    public var audioFileID: String
    public var name: String?
    public var mimeType: String?
    public var size: Int64?
    /// The event the recording was attached to and its track index; nil for `.standalone`.
    public var audioEventID: String? = nil
    public var trackIndex: Int? = nil
}

public enum UploadError: Error, Equatable {
    /// The server derives the stored file's extension from the MIME type and has no branch
    /// for anything else; an unsupported type there produces a file named `<id>undefined`
    /// rather than an error, so this is caught before anything is sent.
    case unsupportedAudioType(String)
    case fileUnreadable(String)
    case rejected(String)
    /// `uploadRecordingToNewAudioEvent` created the event but the upload into it failed.
    /// The event is still there, owned by the caller and with nothing in it (unless the
    /// failure was a client-side timeout while the server was still processing).
    /// `deleteAudioEvent(id:)` removes it; `cleanEmptyAudioEvent` will NOT, because a named
    /// event already has too many keys for that route to count as empty.
    case newAudioEventUploadFailed(audioEventID: String, reason: String)
}

public enum AudioUpload {
    /// The MIME types `getSuffix` (server.ts:141-157) actually understands.
    public static let supportedMIMETypes: Set<String> = [
        "audio/mpeg", "audio/wav", "audio/x-wav", "audio/m4a", "audio/x-m4a",
        "audio/flac", "audio/x-flac", "audio/ogg", "audio/x-ogg", "audio/opus", "audio/x-opus",
    ]

    /// Best-effort MIME type from a file extension, restricted to what the server accepts.
    public static func mimeType(forPathExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/m4a"
        case "flac": return "audio/flac"
        case "ogg": return "audio/ogg"
        case "opus": return "audio/opus"
        default: return nil
        }
    }
}

extension IDTAPClient {
    /// Upload one audio file. `progress` reports bytes sent, 0…1; it reaches 1.0 well before
    /// the call returns, because the server then runs `process_audio.py` before answering.
    ///
    /// Ten minutes by default: the server's own `/makeMelograph` sets exactly that, and an
    /// hour-long recording takes a while to ingest.
    @discardableResult
    public func uploadRecording(fileURL: URL,
                                attachment: AudioEventAttachment,
                                mimeType: String? = nil,
                                timeout: TimeInterval = 10 * 60,
                                progress: ((Double) -> Void)? = nil) async throws -> UploadedRecording {
        let type = try Self.validatedUpload(fileURL: fileURL, mimeType: mimeType)

        let data = try await transport.uploadMultipart(
            path: "/newUploadFile",
            fileURL: fileURL,
            fieldName: "audioFile",
            fileName: fileURL.lastPathComponent,
            mimeType: type,
            fields: attachment.formFields,
            timeout: timeout,
            progress: progress)

        // `{ status: false, message: … }` is a 200 with a refusal inside it.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IDTAPAPIError.decoding("/newUploadFile returned no JSON")
        }
        if object["status"] as? Bool == false {
            throw UploadError.rejected(object["message"] as? String ?? "upload refused")
        }
        guard let payload = object["data"] as? [String: Any],
              let id = payload["audioFileId"] as? String, !id.isEmpty else {
            throw IDTAPAPIError.decoding("/newUploadFile returned no audioFileId")
        }
        var uploaded = UploadedRecording(audioFileID: id,
                                         name: payload["name"] as? String,
                                         mimeType: payload["mimetype"] as? String,
                                         size: (payload["size"] as? NSNumber)?.int64Value)
        if case .addToExisting(let eventID, let track) = attachment {
            uploaded.audioEventID = eventID
            uploaded.trackIndex = track
        }
        return uploaded
    }

    /// Register a new audio event and upload its first track — the web app's "new
    /// recording" flow, as two explicit steps: `initializeAudioEvent(name:eventType:)`, then
    /// `uploadRecording(… .addToExisting(audioEventID: id, trackIndex: 0))`. The result's
    /// `audioEventID` is the event to pass on to `saveAudioMetadata` / `updateSaEstimate`.
    ///
    /// The event is created before the upload starts, so a failed upload leaves an empty
    /// event behind; the error names it (`UploadError.newAudioEventUploadFailed`) so the
    /// caller can `deleteAudioEvent(id:)` or retry into it with `.addToExisting`.
    @discardableResult
    public func uploadRecordingToNewAudioEvent(fileURL: URL,
                                               name: String? = nil,
                                               eventType: String? = nil,
                                               mimeType: String? = nil,
                                               timeout: TimeInterval = 10 * 60,
                                               progress: ((Double) -> Void)? = nil) async throws -> UploadedRecording {
        // Refuse locally BEFORE creating the event, so an unsupported file leaves nothing behind.
        let type = try Self.validatedUpload(fileURL: fileURL, mimeType: mimeType)
        let eventID = try await initializeAudioEvent(name: name, eventType: eventType)
        do {
            return try await uploadRecording(fileURL: fileURL,
                                             attachment: .addToExisting(audioEventID: eventID, trackIndex: 0),
                                             mimeType: type, timeout: timeout, progress: progress)
        } catch {
            throw UploadError.newAudioEventUploadFailed(audioEventID: eventID, reason: "\(error)")
        }
    }

    /// The local checks every upload runs first: a MIME type the server's `getSuffix` knows,
    /// and a file we can actually open. Returns the type to put on the wire.
    static func validatedUpload(fileURL: URL, mimeType: String?) throws -> String {
        let type = mimeType ?? AudioUpload.mimeType(forPathExtension: fileURL.pathExtension) ?? ""
        guard AudioUpload.supportedMIMETypes.contains(type) else {
            throw UploadError.unsupportedAudioType(type.isEmpty ? fileURL.pathExtension : type)
        }
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw UploadError.fileUnreadable(fileURL.path)
        }
        return type
    }

    // MARK: - visualisation jobs
    //
    // Both of these block until a Python process finishes. `/newUploadFile` already kicks
    // off a melograph and spectrogram-data run of its own, so these are for re-running after
    // the sa estimate is corrected — which is the usual reason: the spectrogram's axis is
    // drawn relative to sa.

    @discardableResult
    public func makeSpectrograms(recordingID: String, saEstimate: Double,
                                 timeout: TimeInterval = 20 * 60) async throws -> Data {
        try await transport.postJSON("/makeSpectrograms",
                                     body: try JSONSerialization.data(withJSONObject: [
                                        "recId": recordingID, "saEst": saEstimate]),
                                     timeout: timeout)
    }

    @discardableResult
    public func makeMelograph(recordingID: String, saEstimate: Double,
                              timeout: TimeInterval = 20 * 60) async throws -> Data {
        try await transport.postJSON("/makeMelograph",
                                     body: try JSONSerialization.data(withJSONObject: [
                                        "recId": recordingID, "saEst": saEstimate]),
                                     timeout: timeout)
    }

    /// Whether the spectrogram tiles exist on disk yet. A bare JSON boolean.
    public func spectrogramExists(recordingID: String) async throws -> Bool {
        try await existsFlag("/verifySpectrogram", recordingID: recordingID)
    }

    public func melographExists(recordingID: String) async throws -> Bool {
        try await existsFlag("/verifyMelograph", recordingID: recordingID)
    }

    /// Poll until the artefact appears, or give up.
    ///
    /// Bounded on purpose. A watcher is not entitled to unbounded retries: it stops at
    /// `deadline`, and it stops IMMEDIATELY on an authentication failure rather than
    /// hammering the server with a credential it already knows is bad. "Not ready yet" and
    /// "cannot authenticate" are different answers and only the first one is worth asking
    /// again. Transport failures get a small budget (`toleratedFailures`) before giving up,
    /// so a blip does not abort a twenty-minute job.
    public func waitForArtefact(_ kind: Artefact,
                                recordingID: String,
                                timeout: TimeInterval = 20 * 60,
                                pollInterval: TimeInterval = 5,
                                toleratedFailures: Int = 3,
                                onPoll: ((Int) -> Void)? = nil) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var consecutiveFailures = 0
        var attempt = 0
        while Date() < deadline {
            attempt += 1
            onPoll?(attempt)
            do {
                let ready = kind == .spectrogram
                    ? try await spectrogramExists(recordingID: recordingID)
                    : try await melographExists(recordingID: recordingID)
                consecutiveFailures = 0
                if ready { return true }
            } catch IDTAPAPIError.notSignedIn {
                throw IDTAPAPIError.notSignedIn      // never retry a bad credential
            } catch let IDTAPAPIError.http(status, body) where status == 401 || status == 403 {
                throw IDTAPAPIError.http(status, body)
            } catch {
                consecutiveFailures += 1
                if consecutiveFailures >= toleratedFailures { throw error }
            }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return false
    }

    public enum Artefact: Sendable { case spectrogram, melograph }

    private func existsFlag(_ path: String, recordingID: String) async throws -> Bool {
        let data = try await transport.get(path, query: [URLQueryItem(name: "id", value: recordingID)])
        guard let flag = try? JSONDecoder().decode(Bool.self, from: data) else {
            throw IDTAPAPIError.decoding("\(path) did not return a boolean")
        }
        return flag
    }
}
