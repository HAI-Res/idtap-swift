#if os(macOS)
import AVFoundation
import Foundation
import Observation
import IDTAPCore

/// Edit Transcription ▸ Render Edits…: new audio that follows the trajectories as edited.
///
/// The recording is rebuilt with WORLD by `Tools/model/render_edits.py` (model · autotune's renderer,
/// copied unchanged): stretches nobody edited come out as sung; in an edited trajectory the slow pitch
/// follows the drawn line and the singer's vibrato and wobble stay on top; timing edits are applied
/// when the track still has the same trajectories in the same order.
///
/// The app writes the contour file the renderer reads (IDTAPCore `RenderEditsContours`): the model's
/// original output (`Model Outputs/<run>/model_output.json`, track 0) against the track as saved. The
/// result becomes a new transcription on this Mac, "<title> (edited audio)", holding the edited piece and
/// the rendered recording, so the two can be compared side by side. Everything the run used and wrote
/// is kept in `Local Transcriptions/Rendered Edits/<stamp>/`.
///
/// The renderer needs pyworld, which has no macOS wheel for the model's Python: it is compiled from
/// source on first use (Xcode or its command line tools) into `<model home>/render-lib`
/// (Tools/model/requirements-render.txt), which only the renderer reads.
@Observable
@MainActor
final class EditRenderer {
    enum State: Equatable {
        case idle, running, cancelled
        case finished(URL)
        case failed(String)
    }

    /// What a render starts from.
    struct Source {
        var transcription: URL
        var track: Int
        var runFolder: URL
        var recording: URL
    }

    private(set) var state: State = .idle
    private(set) var phase = ""
    /// The renderer's report.json of the finished run.
    private(set) var report: [String: Any] = [:]
    var isRunning: Bool { state == .running }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var cancelRequested = false

    static var renderer: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_RENDER_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "render_edits", withExtension: "py", subdirectory: "model")
    }
    static var renderLock: URL? { Bundle.main.url(forResource: "requirements-render", withExtension: "txt", subdirectory: "model") }
    static var renderLib: URL { ModelSetup.home.appendingPathComponent("render-lib", isDirectory: true) }
    static var renderLibReady: Bool {
        FileManager.default.fileExists(atPath: renderLib.appendingPathComponent("pyworld").path)
            && FileManager.default.fileExists(atPath: renderLib.appendingPathComponent("pkg_resources").path)
    }
    static var outputsFolder: URL {
        let dir = LocalLibrary.folder.appendingPathComponent("Rendered Edits", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The source for `track` of a transcription on this Mac, or why there is none.
    static func source(transcription: URL?, track: Int, recording: URL?) -> Result<Source, RenderError> {
        guard let transcription else { return .failure(.message("Render Edits works on transcriptions saved on this Mac.")) }
        guard let run = ModelOutputStore.runFolder(for: transcription, track: track) else {
            return .failure(.message("This track has no model output to compare with. Render Edits works on a track the model transcribed (Transcribe Recording… or Transcribe into New Track…)."))
        }
        guard let recording = recording ?? LocalLibrary.recordingURL(for: transcription) else {
            return .failure(.message("This transcription has no recording on this Mac."))
        }
        return .success(Source(transcription: transcription, track: track, runFolder: run, recording: recording))
    }

    struct RenderError: Error, LocalizedError {
        var text: String
        static func message(_ s: String) -> RenderError { RenderError(text: s) }
        var errorDescription: String? { text }
    }

    /// Why Render Edits can't run on this Mac at all, or nil.
    static func problem() -> String? {
        if ModelSetup.problem() != nil { return "Render Edits uses the trajectory model's Python environment. \(ModelSetup.setupHint)" }
        if renderer == nil { return "This copy of IDTAP has no renderer (Resources/model/render_edits.py)." }
        return nil
    }

    func start(_ source: Source, title: String, edited: Piece) {
        guard !isRunning else { return }
        state = .running; cancelRequested = false; report = [:]
        Task { await run(source, title: title, edited: edited) }
    }

    func cancel() {
        guard isRunning else { return }
        cancelRequested = true
        if let process { HelperProcesses.stop(process) }
    }

    private func fail(_ message: String) { state = cancelRequested ? .cancelled : .failed(message) }

    private func run(_ source: Source, title: String, edited: Piece) async {
        if let p = Self.problem() { return fail(p) }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let dir = Self.outputsFolder.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            phase = "Comparing the edits with the model's output…"
            let origURL = source.runFolder.appendingPathComponent("model_output.json")
            let track = source.track
            let contours = try await Task.detached {
                let orig = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: origURL)))
                return try RenderEditsContours.data(orig: orig, origTrack: 0, edited: edited, editedTrack: track)
            }.value
            try contours.write(to: dir.appendingPathComponent("contours.json"))
            phase = "Preparing the recording…"
            let wav = dir.appendingPathComponent("recording-44k.wav")
            let rec = source.recording
            try await Task.detached { try Self.writeWav44k(from: rec, to: wav) }.value
            if cancelRequested { return fail("") }
            if !Self.renderLibReady {
                phase = "Setting up WORLD for Render Edits (compiling it, about a minute; once per Mac)…"
                try await installRenderLib()
            }
            if cancelRequested { return fail("") }
            phase = "Rendering the recording with the edits (WORLD)…"
            let (status, err) = try await runProcess(ModelSetup.python, [
                Self.renderer!.path, "--audio", wav.path, "--contours", dir.appendingPathComponent("contours.json").path,
                "--out", dir.path, "--track", String(track),
            ], extraPath: Self.renderLib.path)
            if cancelRequested { return fail("") }
            guard status == 0 else { return fail("The renderer stopped (exit \(status)).\n" + err) }
            let out = dir.appendingPathComponent("edited.wav")
            guard FileManager.default.fileExists(atPath: out.path) else { return fail("The renderer finished but wrote no edited.wav.\n" + err) }
            report = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("report.json")))) as? [String: Any] ?? [:]
            phase = "Saving the new transcription…"
            var copy = edited
            copy.title = title + " (edited audio)"
            let file = try LocalLibrary.saveCopy(of: copy, title: copy.title)
            try LocalLibrary.attachRecording(out, toFile: file)
            let note: [String: Any] = ["source_transcription": source.transcription.lastPathComponent, "track": track,
                                       "model_run": source.runFolder.lastPathComponent, "recording": source.recording.lastPathComponent,
                                       "new_transcription": file.lastPathComponent, "app_commit": ModelOutputStore.appCommit]
            try? JSONSerialization.data(withJSONObject: note, options: [.prettyPrinted, .sortedKeys])
                .write(to: dir.appendingPathComponent("render.json"))
            try? FileManager.default.removeItem(at: wav)        // the original is kept with its transcription
            state = .finished(file)
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// pyworld (and the setuptools it imports) into <model home>/render-lib, built for the model's Python.
    private func installRenderLib() async throws {
        guard let lock = Self.renderLock else { throw RenderError.message("This copy of IDTAP has no requirements-render.txt.") }
        guard let uv = ModelInstaller.uv else { throw RenderError.message("Setting up Render Edits needs uv, which this Mac doesn't have.") }
        let tmp = Self.renderLib.deletingLastPathComponent().appendingPathComponent("render-lib.partial", isDirectory: true)
        try? FileManager.default.removeItem(at: tmp)
        let (status, err) = try await runProcess(uv, ["pip", "install", "--python", ModelSetup.python.path, "--target", tmp.path,
                                                      "--no-deps", "--require-hashes", "-r", lock.path], extraPath: nil,
                                                 env: ["MACOSX_DEPLOYMENT_TARGET": "14.0"])
        guard status == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw RenderError.message("WORLD (pyworld) could not be set up. It is compiled on this Mac, which needs Xcode or its command line tools (xcode-select --install).\n" + err)
        }
        try? FileManager.default.removeItem(at: Self.renderLib)
        try FileManager.default.moveItem(at: tmp, to: Self.renderLib)
    }

    /// Runs a process to the end; returns its exit status and the last lines of its output.
    private func runProcess(_ exe: URL, _ args: [String], extraPath: String?, env extra: [String: String] = [:]) async throws -> (Int32, String) {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"   // never write into the app bundle
        if let extraPath { env["PYTHONPATH"] = extraPath }
        for (k, v) in extra { env[k] = v }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
        let collected = OutputTail()
        pipe.fileHandleForReading.readabilityHandler = { h in collected.append(h.availableData) }
        return try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                collected.append(pipe.fileHandleForReading.readDataToEndOfFile())
                let status = proc.terminationStatus
                Task { @MainActor in
                    HelperProcesses.ended(proc)
                    cont.resume(returning: (status, collected.tail))
                }
            }
            do {
                try p.run()
                HelperProcesses.started(p)
                process = p
            } catch {
                cont.resume(throwing: RenderError.message("Could not start \(exe.lastPathComponent): \(error.localizedDescription)"))
            }
        }
    }

    /// The recording as 16-bit mono 44.1 kHz WAV, the renderer's own rate (it reads WAV through soundfile).
    nonisolated static func writeWav44k(from src: URL, to dst: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: src)
        let inFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw RenderError.message("The recording's format can't be converted.")
        }
        converter.downmix = true                                   // stereo: the mix, not the left channel
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        try? FileManager.default.removeItem(at: dst)
        let out = try AVAudioFile(forWriting: dst, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 65_536
        var finished = false
        while true {
            guard let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunk) else { break }
            var err: NSError?
            let status = converter.convert(to: buf, error: &err) { want, inStatus in
                if finished { inStatus.pointee = .endOfStream; return nil }
                guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: want) else { inStatus.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf, frameCount: want) } catch { finished = true; inStatus.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { finished = true; inStatus.pointee = .endOfStream; return nil }
                inStatus.pointee = .haveData
                return inBuf
            }
            if let err { throw err }
            if buf.frameLength > 0 { try out.write(from: buf) }
            if status == .endOfStream || status == .error { break }
        }
    }
}

/// The last 4 KB of a process's output, filled from a pipe's background handler.
private final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) {
        guard !d.isEmpty else { return }
        lock.lock(); data.append(d); if data.count > 4096 { data = data.suffix(4096) }; lock.unlock()
    }
    var tail: String {
        lock.lock(); defer { lock.unlock() }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(12)
        return lines.joined(separator: "\n")
    }
}
#endif
