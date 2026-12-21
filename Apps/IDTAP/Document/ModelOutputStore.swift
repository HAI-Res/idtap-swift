import CryptoKit
import Foundation

/// The model's original output of every model transcription, kept unchanged so that Raymond's
/// edits can later become training pairs (goal 3 of the model work: fine-tuning on Raymond's edits). Nothing here is shown in the app.
///
/// `Local Transcriptions/Model Outputs/<run id>/`:
/// - `model_output.json`: the piece exactly as the app imported it (after the phrase division and
///   the swara.studio link): the starting point of the edits. Written once, never again.
/// - `decoded.json`: the model's own tokens per phrase, before the piece was built.
/// - `provenance.json`: what produced it (model, weights and code hashes, settings, Sa, hum,
///   audio name / sha1 / swara.studio id, app commit, time) and the transcription file it became.
///
/// `Model Outputs/index.jsonl` has one line per run; `.model_outputs.json` beside the
/// transcriptions maps each transcription file to its run. The edited half of a pair is the
/// transcription file as last saved; `Tools/model/model_pairs.py` lists and exports pairs.
enum ModelOutputStore {
    nonisolated static var folder: URL {
        let dir = LocalLibrary.folder.appendingPathComponent("Model Outputs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private nonisolated static var mapURL: URL { LocalLibrary.folder.appendingPathComponent(".model_outputs.json") }

    /// The app's git commit, written into the bundle at build time (project.yml), or "unknown".
    nonisolated static var appCommit: String {
        Bundle.main.url(forResource: "app_commit", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    }

    /// The run behind a transcription file, if it came from the model.
    nonisolated static func runID(for transcription: URL) -> String? { readMap()[transcription.lastPathComponent] }

    /// Keep a model run: `piece` is the Piece JSON as it is about to be imported, `decoded` the
    /// helper's decoded.json, `transcription` the file it was imported as. Returns the run folder.
    ///
    /// A run added as a track of an existing transcription (#17) also passes `track` (its index)
    /// and `importedTrack` (that track's phrases as JSON, as added): the edited half of the pair
    /// is then that track, and an edit shows as a change from `imported_track.json`.
    /// `transcription` is nil for a transcription on swara.studio, named by `transcriptionID`.
    @discardableResult
    nonisolated static func save(piece: URL, decoded: URL?, transcription: URL?, transcriptionID: String? = nil,
                                 track: Int? = nil, importedTrack: Data? = nil,
                                 audio: URL?, audioID: String?,
                                 provenance: [String: Any], phraseDivisions: [Double], title: String) throws -> URL {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date())
        let runID = stamp.replacingOccurrences(of: ":", with: "") + "-" + UUID().uuidString.prefix(8).lowercased()
        let dir = folder.appendingPathComponent(runID, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let pieceCopy = dir.appendingPathComponent("model_output.json")
        try fm.copyItem(at: piece, to: pieceCopy)
        if let decoded, fm.fileExists(atPath: decoded.path) {
            try fm.copyItem(at: decoded, to: dir.appendingPathComponent("decoded.json"))
        }
        if let importedTrack { try importedTrack.write(to: dir.appendingPathComponent("imported_track.json")) }
        // Frozen: read-only, so an accidental write fails instead of changing the original.
        for f in ["model_output.json", "decoded.json", "imported_track.json"] {
            let u = dir.appendingPathComponent(f)
            if fm.fileExists(atPath: u.path) { try? fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: u.path) }
        }
        var audioInfo: [String: Any] = ["source": audioID == nil ? "this Mac" : "swara.studio"]
        if let audioID { audioInfo["audio_id"] = audioID }
        for k in ["audio_name", "audio_sha1", "audio_bytes", "audio_s"] { if let v = provenance[k] { audioInfo[String(k.dropFirst(6))] = v } }
        if let audio { audioInfo["path_at_transcription"] = audio.path }
        func sha1(_ u: URL) -> String? { (try? Data(contentsOf: u)).map { Insecure.SHA1.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
        let modelOutputSha1 = sha1(pieceCopy)
        // The transcription file as imported (re-serialized by the import, so not byte-equal to
        // model_output.json): a later sha1 that differs means Raymond edited and saved it.
        let importedSha1 = track == nil ? transcription.flatMap(sha1) : nil
        var record: [String: Any] = [
            "run_id": runID,
            "created_at": stamp,
            "app_commit": appCommit,
            "title": title,
            "transcription_file": transcription?.lastPathComponent ?? NSNull(),
            "model": provenance["model"] ?? NSNull(),
            "weights_sha1": provenance["weights_sha1"] ?? NSNull(),
            "tree_sha1": provenance["tree_sha1"] ?? NSNull(),
            "pinned_copy_at": provenance["copied_at"] ?? NSNull(),
            "settings": provenance["settings"] ?? NSNull(),
            "tonic_estimated": provenance["tonic_estimated"] ?? NSNull(),
            "tonic_hz": tonic(of: pieceCopy) ?? NSNull(),
            "hum_hz": provenance["hum_hz"] ?? [],
            "phrase_divisions_s": phraseDivisions,
            "audio": audioInfo,
            "model_output_sha1": modelOutputSha1 ?? NSNull(),
            "transcription_sha1_at_import": importedSha1 ?? NSNull(),
            "files": ["model_output.json", "decoded.json", "provenance.json"] + (importedTrack == nil ? [] : ["imported_track.json"]),
        ]
        if let track { record["track"] = track; record["kind"] = "track" } else { record["kind"] = "file" }
        if let transcriptionID { record["transcription_id"] = transcriptionID }
        let json = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: dir.appendingPathComponent("provenance.json"), options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dir.appendingPathComponent("provenance.json").path)
        // The index: one compact line per run.
        let line = try JSONSerialization.data(withJSONObject: [
            "run_id": runID, "created_at": stamp, "transcription_file": transcription?.lastPathComponent ?? NSNull(),
            "track": track ?? NSNull(), "transcription_id": transcriptionID ?? NSNull(),
            "audio_sha1": audioInfo["sha1"] ?? NSNull(), "audio_id": audioID ?? NSNull(),
            "model": record["model"]!, "weights_sha1": record["weights_sha1"]!, "tree_sha1": record["tree_sha1"]!,
        ] as [String: Any], options: [.sortedKeys])
        let index = folder.appendingPathComponent("index.jsonl")
        if !fm.fileExists(atPath: index.path) { fm.createFile(atPath: index.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: index) {
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: line + Data("\n".utf8))
        }
        // A track's run is keyed "<file>#<track>"; a run on swara.studio has no file to map.
        if let transcription {
            var map = readMap()
            map[mapKey(transcription.lastPathComponent, track: track)] = runID
            if let data = try? JSONEncoder().encode(map) { try? data.write(to: mapURL, options: .atomic) }
        }
        return dir
    }

    nonisolated static func mapKey(_ file: String, track: Int?) -> String { track.map { "\(file)#\($0)" } ?? file }

    /// The model run behind one track of a transcription file, for Render Edits: the track's own run
    /// (Transcribe into New Track…) if it has one, else the file's run when `track` is 0 (Transcribe
    /// Recording… writes the model's output as track 0). Returns the run's folder.
    nonisolated static func runFolder(for transcription: URL, track: Int) -> URL? {
        let map = readMap(), name = transcription.lastPathComponent
        guard let id = map[mapKey(name, track: track)] ?? (track == 0 ? map[name] : nil) else { return nil }
        let dir = folder.appendingPathComponent(id, isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("model_output.json").path) ? dir : nil
    }

    /// A transcription file went to the Trash: it no longer stands for its run, so a later file
    /// given the same name is not taken as that run's edited half. The run folder is kept.
    nonisolated static func forget(transcriptionFile name: String) {
        var map = readMap()
        let keys = map.keys.filter { $0 == name || $0.hasPrefix(name + "#") }   // its track runs too
        guard !keys.isEmpty else { return }
        for k in keys { map.removeValue(forKey: k) }
        if let data = try? JSONEncoder().encode(map) { try? data.write(to: mapURL, options: .atomic) }
    }

    private nonisolated static func readMap() -> [String: String] {
        (try? Data(contentsOf: mapURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private nonisolated static func tonic(of piece: URL) -> Double? {
        guard let data = try? Data(contentsOf: piece), let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raga = obj["raga"] as? [String: Any] else { return nil }
        return (raga["fundamental"] as? NSNumber)?.doubleValue
    }
}
