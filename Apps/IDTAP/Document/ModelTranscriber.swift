#if os(macOS)
import Foundation
import Observation
import IDTAPCore

/// The model helpers running now, so quitting stops them: macOS does not stop a child process
/// when its parent quits. Each helper also stops itself, and what it started, if the app goes
/// away without telling it (Tools/model/helper_guard.py).
@MainActor
enum HelperProcesses {
    private static var running: [ObjectIdentifier: Process] = [:]
    static func started(_ p: Process) { running[ObjectIdentifier(p)] = p }
    static func ended(_ p: Process) { running[ObjectIdentifier(p)] = nil }
    /// Stop a helper and what it started: SIGTERM to its process group (the helper leads its own
    /// group), and SIGKILL 3 s later if it is still running (a Python signal handler waits while
    /// the helper is inside a long C call, such as loading the model).
    static func stop(_ p: Process) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        if kill(-pid, SIGTERM) != 0 { p.terminate() }       // no group yet: the helper is just starting
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if p.isRunning { kill(-pid, SIGKILL); kill(pid, SIGKILL) }
        }
    }
    /// At quit. The app will be gone before a SIGKILL could follow; the helper's own watcher
    /// (helper_guard.py) sends it.
    static func stopAll() {
        for p in running.values where p.isRunning {
            let pid = p.processIdentifier
            if kill(-pid, SIGTERM) != 0 { p.terminate() }
        }
        running = [:]
    }
}

/// The decoding the app transcribes with, sent to the helper as explicit flags on every run.
/// Pinned on purpose (docs/model-integration.md): the helper refuses settings that differ from
/// `<model home>/PINNED.json`, so a change here is a deliberate change in both places.
struct TranscriptionSettings: Equatable, Sendable {
    var rerank: Int
    var cutter: String
    var overlapSeconds: Double
    var octaveMargin: Double
    var device: String
    /// "auto": steady hum (mains, fridge…) found in the pauses is notched out first (hum_filter.py).
    var humFilter: String

    /// rg_world_tx, rerank 4 (greedy + 4 samples at T 0.6 in one batch, best harmonic fit kept), voicing cutter (50 dB gate, in the pinned code), 0.5 s overlap,
    /// octave check margin 1.25 (min 0.1 s, skip cosine: fixed in the pinned decode_phrase), the Mac's GPU (mps; the helper falls back to CPU),
    /// hum filter auto.
    static let pinned = TranscriptionSettings(rerank: 4, cutter: "voicing", overlapSeconds: 0.5, octaveMargin: 1.25, device: "mps",
                                              humFilter: "auto")

    var arguments: [String] {
        ["--rerank", String(rerank), "--cutter", cutter, "--overlap", String(overlapSeconds),
         "--octave-margin", String(octaveMargin), "--device", device, "--hum-filter", humFilter]
    }
}

/// Which model transcribes: the trajectory model (rg_world_tx; Hindustani, writes vowels) or the student
/// (HAI-Res/autotranscribe-synth-loss; any tradition, trajectories and syllable starts without text).
enum TranscriptionModel: String, CaseIterable, Identifiable, Sendable {
    case rgWorldTx = "rg_world_tx"
    case student
    var id: String { rawValue }
    var label: String { self == .rgWorldTx ? "Hindustani LM-RL model" : "Syllable proposer-refiner distilled model" }
}

/// Where a run happens: on this Mac (the pinned helper), or on the lab's worker over ssh, which can
/// also separate the voice from an accompanied recording first (Tools/model/idtap_submit.py).
enum TranscriptionPlace: String, CaseIterable, Identifiable, Sendable {
    case thisMac, labServer
    var id: String { rawValue }
    var label: String { self == .thisMac ? "On this Mac" : "On the lab server" }
}

/// Where the model lives on this Mac and what is missing: `~/idtap-model` (or
/// `IDTAP_MODEL_HOME`) holds the venv, the pinned code and the weights; the helper scripts
/// ship inside the app (Resources/model, from Tools/model).
enum ModelSetup {
    static var home: URL {
        if let h = ProcessInfo.processInfo.environment["IDTAP_MODEL_HOME"] { return URL(fileURLWithPath: (h as NSString).expandingTildeInPath) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("idtap-model", isDirectory: true)
    }
    static var python: URL { home.appendingPathComponent(".venv/bin/python") }
    static var helper: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_MODEL_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "idtap_transcribe", withExtension: "py", subdirectory: "model")
    }
    /// The helper for a run on the lab's worker. It needs only the system Python and ssh access to the worker.
    static var submitHelper: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_SUBMIT_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "idtap_submit", withExtension: "py", subdirectory: "model")
    }
    /// A Python for the helpers that need only the standard library (the separation chain, the
    /// lab-server helper): one of the installed environments, so a Mac without the Xcode command
    /// line tools needs nothing more; /usr/bin/python3 otherwise.
    static var systemPython: URL {
        let fm = FileManager.default
        for env in ["student/.venv", ".venv", "separate/.venv", "atsl/.venv"] {
            let py = home.appendingPathComponent(env + "/bin/python")
            if fm.isExecutableFile(atPath: py.path) { return py }
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }
    /// Where the missing-model messages send people.
    static let setupHint = "Choose File > Set Up Models… to install it."
    /// Voice separation on this Mac (Tools/model/separate_pin.py): environment and checkpoints in <home>/separate.
    static var chainHelper: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_CHAIN_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "idtap_chain", withExtension: "py", subdirectory: "model")
    }
    static func separateProblem() -> String? {
        let fm = FileManager.default
        guard let chain = chainHelper, fm.fileExists(atPath: chain.path), fm.isExecutableFile(atPath: systemPython.path) else {
            return "This copy of IDTAP has no separation helper (Resources/model)."
        }
        guard fm.isExecutableFile(atPath: home.appendingPathComponent("separate/.venv/bin/python").path),
              fm.fileExists(atPath: home.appendingPathComponent("separate/SEPARATE_PINNED.json").path) else {
            return "Voice separation isn't set up on this Mac (about 1.5 GB of models). \(setupHint) Or run on the lab server."
        }
        return nil
    }
    /// The student on this Mac (Tools/model/student_pin.py): its own environment, code and checkpoint in <home>/student.
    static var studentPython: URL { home.appendingPathComponent("student/.venv/bin/python") }
    static var studentHelper: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_STUDENT_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "idtap_student", withExtension: "py", subdirectory: "model")
    }
    static func studentProblem() -> String? {
        let fm = FileManager.default
        guard let helper = studentHelper, fm.fileExists(atPath: helper.path) else { return "This copy of IDTAP has no helper for the syllable proposer-refiner model (Resources/model)." }
        guard fm.isExecutableFile(atPath: studentPython.path),
              fm.fileExists(atPath: home.appendingPathComponent("student/STUDENT_PINNED.json").path) else {
            return "The syllable proposer-refiner model isn't set up on this Mac. \(setupHint)"
        }
        return nil
    }
    /// Why a run on the lab server cannot start here, or nil.
    static func remoteProblem() -> String? {
        let fm = FileManager.default
        guard submitHelper.map({ fm.fileExists(atPath: $0.path) }) == true else { return "This copy of IDTAP has no lab-server helper (Resources/model)." }
        guard fm.isExecutableFile(atPath: systemPython.path) else { return "The lab server needs a Python on this Mac: install any model in File > Set Up Models…, or the Xcode command line tools." }
        return nil
    }
    /// Why transcription cannot run here yet, or nil when everything it needs is in place.
    static func problem() -> String? {
        let fm = FileManager.default
        guard helper.map({ fm.fileExists(atPath: $0.path) }) == true else { return "This copy of IDTAP has no model helper (Resources/model)." }
        guard fm.isExecutableFile(atPath: python.path),
              fm.fileExists(atPath: home.appendingPathComponent("PINNED.json").path) else {
            return "The transcription model isn't set up on this Mac. \(setupHint)"
        }
        return nil
    }
}

/// Runs the model helper on one recording: phase and progress from its JSON events, Cancel,
/// and the Piece JSON it wrote.
@Observable
@MainActor
final class ModelTranscriber {
    enum State: Equatable {
        case idle
        case running
        case finished(URL)
        case failed(String)
        case cancelled
    }

    private(set) var state: State = .idle
    private(set) var phase = ""
    private(set) var done = 0
    private(set) var total = 0
    private(set) var tonicHz: Double?
    private(set) var tonicEstimated = false
    /// The hum removed before transcribing (Hz, fundamental first); empty when there was none.
    private(set) var humHz: [Double] = []
    /// What the helper reported about the model and settings of the finished run.
    private(set) var provenance: [String: Any] = [:]
    /// The audio the model heard (the file passed to the helper).
    private(set) var audioURL: URL?
    /// The model's own output (tokens per phrase), written by the helper beside the piece.
    func decodedURL(for out: URL) -> URL { out.deletingLastPathComponent().appendingPathComponent("decoded.json") }
    /// The middle of each pause between sung phrases (s): the app divides the transcription there,
    /// so each phrase starts and ends with silence and its first and last sung dots can be dragged.
    private(set) var phraseDivisions: [Double] = []

    /// Divide the helper's transcription (one phrase) at each given time, with the editor's own
    /// phrase-division operation (inside a silence it divides at exactly that time).
    nonisolated static func dividePhrases(file: URL, at times: [Double]) throws -> Int {
        var piece = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: file)))
        for t in times.sorted() {
            let i = piece.phraseIdxFromTime(t, track: 0)
            guard i >= 0 else { continue }
            try piece.insertPhraseDivision(track: 0, phraseIdx: i, at: t)
        }
        try piece.toJSON().serializedData().write(to: file, options: .atomic)
        return piece.phraseGrid.first?.count ?? 0
    }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdoutBuffer = Data()
    @ObservationIgnored private var stderrTail = Data()
    @ObservationIgnored private var errorMessage: String?
    @ObservationIgnored private var sawDone = false
    @ObservationIgnored private var cancelRequested = false
    /// In a separation pass: its progress events count the separator's steps, not phrases.
    @ObservationIgnored private var separating = false

    var isRunning: Bool { state == .running }

    /// Start transcribing `audio`. `tonic` nil asks the helper to estimate Sa.
    /// `accompanied` separates the voice first: on the lab server's worker, or on this Mac
    /// (Tools/model/idtap_chain.py runs idtap_separate.py, then the model helper on the stem).
    func start(audio: URL, title: String, raga: String, female: Bool, tonic: Double?,
               settings: TranscriptionSettings = .pinned, model: TranscriptionModel = .rgWorldTx,
               place: TranscriptionPlace = .thisMac, accompanied: Bool = false, language: String? = nil) {
        guard !isRunning else { return }
        if model == .student, tonic == nil { state = .failed("The syllable proposer-refiner model needs Sa in Hz."); return }
        var setupProblem = place == .labServer ? ModelSetup.remoteProblem()
            : model == .student ? ModelSetup.studentProblem() : ModelSetup.problem()
        if setupProblem == nil, place == .thisMac, accompanied { setupProblem = ModelSetup.separateProblem() }
        if let setupProblem { state = .failed(setupProblem); return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("idtap-transcribe-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = title.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let out = dir.appendingPathComponent((stem.isEmpty ? "Transcription" : stem) + ".json")

        var args = [ModelSetup.helper!.path, "--audio", audio.path, "--out", out.path, "--voice", female ? "F" : "M",
                    "--title", title, "--raga", raga, "--home", ModelSetup.home.path,
                    "--decoded-out", dir.appendingPathComponent("decoded.json").path] + settings.arguments
        if let tonic { args += ["--tonic", String(tonic)] }
        var executable = ModelSetup.python
        if place == .thisMac, model == .student, let tonic {
            executable = ModelSetup.studentPython
            args = [ModelSetup.studentHelper!.path, "--audio", audio.path, "--out", out.path, "--voice", female ? "F" : "M",
                    "--title", title, "--tonic", String(tonic), "--home", ModelSetup.home.path]
            if !raga.isEmpty { args += ["--raga", raga] }
            if let language { args += ["--language", language] }
        }
        if place == .labServer {
            executable = ModelSetup.systemPython
            args = [ModelSetup.submitHelper!.path, audio.path, "--out", out.path, "--model", model.rawValue,
                    "--voice", female ? "F" : "M", "--title", title]
            if !raga.isEmpty { args += ["--raga", raga] }
            if let tonic { args += ["--tonic", String(tonic)] }
            if model == .student, let language { args += ["--language", language] }
            if !accompanied { args.append("--no-separate") }
        }
        if place == .thisMac, accompanied, let chain = ModelSetup.chainHelper {
            // the same command, with the stem in place of the recording, after the separation
            let modelCommand = [executable.path] + args.map { $0 == audio.path ? "{STEM}" : $0 }
            executable = ModelSetup.systemPython
            args = [chain.path, "--audio", audio.path, "--home", ModelSetup.home.path, "--"] + modelCommand
        }
        separating = false
        audioURL = audio

        let p = Process()
        p.executableURL = executable
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"   // never write into the app bundle
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            Task { @MainActor in self?.receive(stdout: data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            Task { @MainActor in self?.receive(stderr: data) }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus, reason = proc.terminationReason
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in
                HelperProcesses.ended(proc)
                self?.receive(stdout: rest)
                self?.finish(status: status, signalled: reason == .uncaughtSignal, out: out)
            }
        }
        phase = place == .labServer ? "Sending the recording to the lab server…" : "Starting the model…"; done = 0; total = 0; tonicHz = nil; provenance = [:]; phraseDivisions = []; humHz = []
        stdoutBuffer = Data(); stderrTail = Data(); errorMessage = nil; sawDone = false; cancelRequested = false
        do {
            try p.run()
            HelperProcesses.started(p)
            process = p
            state = .running
        } catch {
            state = .failed("Could not start Python (\(executable.path)): \(error.localizedDescription)")
        }
    }

    func cancel() {
        guard isRunning, let process else { return }
        cancelRequested = true
        HelperProcesses.stop(process)
    }

    private func receive(stdout data: Data) {
        guard !data.isEmpty else { return }
        stdoutBuffer.append(data)
        while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<nl]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nl)
            if let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] { handle(obj) }
        }
    }

    private func receive(stderr data: Data) {
        guard !data.isEmpty else { return }
        stderrTail.append(data)
        if stderrTail.count > 8192 { stderrTail.removeFirst(stderrTail.count - 8192) }
    }

    private func handle(_ e: [String: Any]) {
        switch e["event"] as? String {
        case "phase":
            switch e["phase"] as? String {
            // The lab server's stages before any model runs (Tools/model/idtap_submit.py).
            case "upload": phase = "Sending the recording to the lab server…"; done = 0; total = 0
            case "queued":
                let ahead = e["ahead"] as? Int ?? 0
                phase = ahead > 0 ? "On the lab server, waiting: another transcription is running there…"
                                  : "On the lab server, waiting for it to start…"
                done = 0; total = 0
            case "denoise": phase = "Cleaning the recording…"; separating = true; done = 0; total = 0
            case "separate": phase = "Separating the voice…"; separating = true; done = 0; total = 0
            case "load": phase = "Reading the recording…"; separating = false; done = 0; total = 0
            case "lyrics": phase = "Hearing the words…"; separating = true; done = 0; total = 0
            case "hum": phase = "Checking for hum…"
            case "tonic": phase = "Finding Sa…"
            case "cut": phase = "Cutting phrases…"
            case "decode": separating = false; phase = total > 0 ? "Phrase 1 of \(total)…" : "Transcribing…"
            default: break
            }
        case "tonic":
            tonicHz = e["hz"] as? Double
            tonicEstimated = e["estimated"] as? Bool ?? false
        case "hum":
            humHz = (e["hz"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        case "phrases":
            total = e["total"] as? Int ?? 0
        case "separated":
            separating = false; done = 0; total = 0
        case "progress":
            done = e["done"] as? Int ?? done
            total = e["total"] as? Int ?? total
            if !separating { phase = done < total ? "Phrase \(done + 1) of \(total)…" : "Writing the transcription…" }
        case "done":
            sawDone = true
            provenance = e["provenance"] as? [String: Any] ?? [:]
            phraseDivisions = (e["phrase_divisions"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        case "error":
            errorMessage = e["message"] as? String
        default:
            break
        }
    }

    private func finish(status: Int32, signalled: Bool, out: URL) {
        process = nil
        // A cancelled or failed run leaves nothing behind (the helper writes OUT.tmp, then renames).
        let succeeded = !cancelRequested && status == 0 && FileManager.default.fileExists(atPath: out.path)
        if !succeeded { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
        if cancelRequested {
            state = .cancelled
        } else if status == 0, FileManager.default.fileExists(atPath: out.path) {
            // (exit 0 with the file in place is success even if the last event line raced the exit)
            state = .finished(out)
        } else if let errorMessage {
            state = .failed(errorMessage)
        } else {
            let tail = String(decoding: stderrTail, as: UTF8.self).split(separator: "\n").suffix(6).joined(separator: "\n")
            state = .failed("The model stopped (\(signalled ? "signal" : "exit") \(status)).\n\(tail)")
        }
    }
}
#endif

#if os(macOS)
import IDTAPAudio

extension ModelSetup {
    /// The voice model (two-pass Klatt predictor, atsl_pin.py): its own environment, as atsl's
    /// locked versions differ from the transcription model's.
    static var voicePython: URL { home.appendingPathComponent("atsl/.venv/bin/python") }
    static var voiceHelper: URL? {
        if let h = ProcessInfo.processInfo.environment["IDTAP_VOICE_HELPER"] { return URL(fileURLWithPath: h) }
        return Bundle.main.url(forResource: "idtap_voice_preset", withExtension: "py", subdirectory: "model")
    }
    static func voiceProblem() -> String? {
        let fm = FileManager.default
        guard voiceHelper.map({ fm.fileExists(atPath: $0.path) }) == true else { return "This copy of IDTAP has no voice helper (Resources/model)." }
        guard fm.isExecutableFile(atPath: voicePython.path),
              fm.fileExists(atPath: home.appendingPathComponent("atsl/ATSL_PINNED.json").path) else {
            return "The voice model isn't set up on this Mac. \(setupHint)"
        }
        return nil
    }
}

/// Makes a voice preset from a recording with the voice helper (idtap_voice_preset.py): the
/// two-pass Klatt predictor's pass 1, after hum removal. Same event protocol as the transcriber.
@Observable
@MainActor
final class VoicePresetMaker {
    enum State: Equatable { case idle, running, finished(VocalVoice), failed(String) }
    private(set) var state: State = .idle
    private(set) var phase = ""
    /// 4 s stretches of singing the voice was made from, and whether that is too few for tilt and
    /// bandwidth to mean much (under ~2 minutes of singing; idtap_voice_preset.LOW_CHUNKS).
    private(set) var chunks = 0
    private(set) var tooLittleSinging = false
    var isRunning: Bool { state == .running }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var stderrTail = Data()
    @ObservationIgnored private var errorMessage: String?

    /// Make the preset of `recordings` (pooled: one singer), written to `out` (atsl's preset JSON).
    func start(recordings: [URL], name: String, out: URL) {
        guard !isRunning else { return }
        if let problem = ModelSetup.voiceProblem() { state = .failed(problem); return }
        let p = Process()
        p.executableURL = ModelSetup.voicePython
        p.arguments = [ModelSetup.voiceHelper!.path, "--audio"] + recordings.map(\.path)
            + ["--out", out.path, "--name", name, "--hum-filter", TranscriptionSettings.pinned.humFilter, "--home", ModelSetup.home.path]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"; env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe; p.standardInput = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            Task { @MainActor in self?.receive(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            Task { @MainActor in
                guard let self, !d.isEmpty else { return }
                self.stderrTail.append(d)
                if self.stderrTail.count > 4096 { self.stderrTail.removeFirst(self.stderrTail.count - 4096) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in
                HelperProcesses.ended(proc)
                guard let self else { return }
                self.receive(rest)
                self.process = nil
                if status == 0, let data = try? Data(contentsOf: out), let v = try? VocalVoice.fromPreset(data) {
                    self.state = .finished(v)
                } else {
                    let tail = String(decoding: self.stderrTail, as: UTF8.self).split(separator: "\n").suffix(3).joined(separator: "\n")
                    self.state = .failed(self.errorMessage ?? "Making the voice stopped (exit \(status)).\n\(tail)")
                }
            }
        }
        phase = "Starting…"; buffer = Data(); stderrTail = Data(); errorMessage = nil; chunks = 0; tooLittleSinging = false
        do { try p.run(); HelperProcesses.started(p); process = p; state = .running }
        catch { state = .failed("Could not start Python (\(ModelSetup.voicePython.path)): \(error.localizedDescription)") }
    }

    func cancel() { if let process { HelperProcesses.stop(process) } }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let e = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            switch e["event"] as? String {
            case "phase":
                switch e["phase"] as? String {
                case "load": phase = "Reading the recording…"
                case "hum": phase = "Checking for hum…"
                case "preset": phase = "Listening to the voice…"
                default: break
                }
            case "error": errorMessage = e["message"] as? String
            case "done":
                chunks = e["chunks"] as? Int ?? 0
                tooLittleSinging = e["low"] as? Bool ?? false
            default: break
            }
        }
    }
}
#endif
