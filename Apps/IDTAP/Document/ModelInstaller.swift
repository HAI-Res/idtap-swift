#if os(macOS)
import Foundation
import IDTAPAPI

/// Sets up the models on this Mac from inside the app (docs/model-integration.md, "Set Up Models").
/// The lab's own files (trajectory model, student, voice predictor) come from swara.studio with the
/// signed-in session (`/models/manifest`, `/models/file/<name>`), or from a pack folder on disk; the
/// separation models and the lyrics recognisers come from their public hosts. Each piece is
/// installed by Tools/model/model_install.py, run through uv (bundled in a release, or found on this Mac).
@Observable
@MainActor
final class ModelInstaller {
    enum Component: String, CaseIterable, Identifiable {
        case student, lyrics, separate, trajectory, voice
        var id: String { rawValue }
        var title: String {
            switch self {
            case .student: "Syllable proposer-refiner distilled model"
            case .lyrics: "Words (lyrics)"
            case .separate: "Voice separation"
            case .trajectory: "Hindustani LM-RL model"
            case .voice: "Voice presets"
            }
        }
        var detail: String {
            switch self {
            case .student: "A vocal trajectory model for any tradition: it estimates syllables and cuts trajectories at them. 31 MB to download, about 1.1 GB installed."
            case .lyrics: "Hears the words of Hindustani and Cantonese singing and times them. About 7 GB, from Hugging Face. Needs the syllable proposer-refiner model."
            case .separate: "Takes the voice out of an accompanied recording. About 1.5 GB of public models, and about 1 GB of packages."
            case .trajectory: "A vocal trajectory model for Hindustani music; it writes Hindi vowels and estimates Sa. 388 MB to download, about 1.5 GB installed."
            case .voice: "Matches the synthesised voice to the singer in a recording. 52 MB to download, about 1 GB installed."
            }
        }
        /// From the lab's pack (swara.studio or a folder); the others are public downloads.
        var fromPack: Bool { self == .student || self == .trajectory || self == .voice }
    }
    enum Status: Equatable { case idle, working(String), failed(String) }

    private(set) var status: [Component: Status] = [:]
    /// Download progress 0...1 while a pack file is arriving; nil otherwise.
    private(set) var fraction: [Component: Double] = [:]
    /// Bumped when something was installed, so views re-read what is on disk.
    private(set) var revision = 0
    var isBusy: Bool { status.values.contains { if case .working = $0 { true } else { false } } }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cancelled = false

    static let shared = ModelInstaller()

    func isInstalled(_ c: Component) -> Bool {
        _ = revision
        let fm = FileManager.default, home = ModelSetup.home
        switch c {
        case .student: return ModelSetup.studentProblem() == nil
        case .lyrics: return fm.fileExists(atPath: home.appendingPathComponent("student/LYRICS_READY.json").path)
        case .separate: return ModelSetup.separateProblem() == nil
        case .trajectory: return ModelSetup.problem() == nil
        case .voice: return ModelSetup.voiceProblem() == nil
        }
    }

    /// uv: the copy inside the app (a release), `IDTAP_UV`, or one already on this Mac.
    static var uv: URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let e = ProcessInfo.processInfo.environment["IDTAP_UV"] { candidates.append(e) }
        if let b = Bundle.main.url(forResource: "uv", withExtension: nil, subdirectory: "bin") { candidates.append(b.path) }
        let home = fm.homeDirectoryForCurrentUser.path
        candidates += ["/opt/homebrew/bin/uv", home + "/.local/bin/uv", home + "/.cargo/bin/uv", "/usr/local/bin/uv"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static let notSwitchedOn = "Model downloads are not switched on at swara.studio yet. Use \"Install from Folder…\" with a copy of the model pack."

    /// Where downloaded pack files wait until they are installed.
    static var downloads: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("studio.swara.idtap/model-pack", isDirectory: true)
    }

    /// Install `components` in order (missing prerequisites first). `pack` is a folder holding a
    /// downloaded pack (manifest.json and its archives); nil downloads from swara.studio.
    func install(_ components: [Component], transport: Transport?, pack: URL? = nil) {
        guard !isBusy else { return }
        var order: [Component] = []
        for c in components {
            if c == .lyrics, !isInstalled(.student), !order.contains(.student) { order.append(.student) }
            if !order.contains(c) { order.append(c) }
        }
        cancelled = false
        for c in order { status[c] = .working("Waiting…") }
        task = Task {
            var failed: Set<Component> = []
            for c in order {
                if cancelled { status[c] = .idle; continue }
                if c == .lyrics, failed.contains(.student) {      // the only dependency: lyrics runs in the student's environment
                    status[c] = .failed("Not installed: the syllable proposer-refiner model has to go in first.")
                    continue
                }
                let problem = await installOne(c, transport: transport, pack: pack)
                fraction[c] = nil
                if let problem {
                    status[c] = cancelled ? .idle : .failed(problem)
                    failed.insert(c)
                } else {
                    status[c] = .idle
                }
                revision += 1
            }
        }
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        if let process { HelperProcesses.stop(process) }
    }

    private func installOne(_ c: Component, transport: Transport?, pack: URL?) async -> String? {
        guard let uv = Self.uv else {
            return "This copy of IDTAP has no uv (the tool that builds the Python environments). Install it with `brew install uv`, or use a released build."
        }
        guard let script = Bundle.main.url(forResource: "model_install", withExtension: "py", subdirectory: "model")
                ?? ProcessInfo.processInfo.environment["IDTAP_MODEL_INSTALL"].map({ URL(fileURLWithPath: $0) }) else {
            return "This copy of IDTAP has no installer (Resources/model)."
        }
        var args = ["run", "-q", "--no-project", "--python", "3.12", script.path,
                    "--component", c.rawValue, "--home", ModelSetup.home.path, "--uv", uv.path]
        var downloaded: URL?
        if c.fromPack {
            var folder = pack
            if folder == nil {
                guard let transport, transport.token?.isEmpty == false else { return "Sign in to swara.studio first: the lab's models are downloaded with your account." }
                let dir = Self.downloads
                do {
                    status[c] = .working("Asking swara.studio…")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let manifest = try await transport.get("/models/manifest")
                    try manifest.write(to: dir.appendingPathComponent("manifest.json"))
                    // A server without the route answers with its web page, not a list.
                    guard let m = (try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any] else { return Self.notSwitchedOn }
                    guard let comp = (m["components"] as? [String: Any])?[c.rawValue] as? [String: Any],
                          let name = comp["file"] as? String, !name.contains("/") else {
                        return "swara.studio's model list has no \(c.title.lowercased())."
                    }
                    let size = ((m["files"] as? [[String: Any]])?.first { $0["name"] as? String == name }?["size"] as? NSNumber)?.int64Value
                    let dest = dir.appendingPathComponent(name)
                    let onDisk = ((try? FileManager.default.attributesOfItem(atPath: dest.path)[.size]) as? NSNumber)?.int64Value
                    if size == nil || onDisk != size {
                        status[c] = .working("Downloading…")
                        fraction[c] = 0
                        try await transport.download(path: "/models/file/" + name, to: dest) { [weak self] f in
                            Task { @MainActor in if self?.fraction[c] != nil { self?.fraction[c] = f } }
                        }
                        fraction[c] = nil
                    }
                    downloaded = dest
                } catch DownloadError.badStatus(let code) {
                    return code == 401 || code == 403 ? "swara.studio did not accept this sign-in. Sign out and in again."
                        : code == 404 ? Self.notSwitchedOn
                        : "swara.studio answered \(code)."
                } catch IDTAPAPIError.notSignedIn {
                    return "Sign in to swara.studio first: the lab's models are downloaded with your account."
                } catch IDTAPAPIError.http(404, _) {
                    return Self.notSwitchedOn
                } catch {
                    if cancelled { return "Cancelled." }
                    return "Could not download from swara.studio: \(error.localizedDescription)"
                }
                folder = dir
            }
            args += ["--pack", folder!.path]
        }
        if cancelled { return "Cancelled." }
        status[c] = .working("Starting…")
        let (code, message) = await run(uv, args) { [weak self] phase in
            let text: String? = switch phase {
            case "check": "Checking the download…"
            case "unpack": "Unpacking…"
            case "environment": "Building its Python environment (downloads packages)…"
            case "download": c == .lyrics ? "Downloading the recognisers (about 7 GB)…" : "Downloading the models (about 1.5 GB)…"
            case "verify": "Verifying…"
            default: nil
            }
            if let text, let self, self.process != nil, case .working = self.status[c] ?? .idle { self.status[c] = .working(text) }
        }
        if code == 0 {
            if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
            return nil
        }
        if code == 5, let downloaded { try? FileManager.default.removeItem(at: downloaded) }   // damaged: fetch it again next time
        return cancelled ? "Cancelled." : (message ?? "The installer stopped (exit \(code)).")
    }

    /// Run the installer; `phase` gets each phase event. Returns the exit code and its error message, if it sent one.
    private func run(_ executable: URL, _ args: [String], phase: @escaping @MainActor (String) -> Void) async -> (Int32, String?) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = executable
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PYTHONUNBUFFERED"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
            let box = EventBox()
            out.fileHandleForReading.readabilityHandler = { h in
                for e in box.feed(h.availableData) {
                    if e["event"] as? String == "phase", let ph = e["phase"] as? String { Task { @MainActor in phase(ph) } }
                }
            }
            err.fileHandleForReading.readabilityHandler = { h in box.note(h.availableData) }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                _ = box.feed(out.fileHandleForReading.readDataToEndOfFile())
                let message = box.error ?? (proc.terminationStatus == 0 ? nil : box.tail)
                Task { @MainActor in
                    HelperProcesses.ended(proc)
                    self.process = nil
                    cont.resume(returning: (proc.terminationStatus, message))
                }
            }
            do { try p.run(); HelperProcesses.started(p); process = p }
            catch { cont.resume(returning: (-1, "Could not start uv (\(executable.path)): \(error.localizedDescription)")) }
        }
    }
}

/// Splits the installer's stdout into JSON events and keeps its error message and the end of stderr.
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data(), stderr = Data()
    private(set) var error: String?
    var tail: String? {
        lock.lock(); defer { lock.unlock() }
        let lines = String(decoding: stderr, as: UTF8.self).split(separator: "\n").suffix(3)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    func note(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        stderr.append(data)
        if stderr.count > 4096 { stderr.removeFirst(stderr.count - 4096) }
    }
    func feed(_ data: Data) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        var events: [[String: Any]] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let e = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if e["event"] as? String == "error" { error = e["message"] as? String }
            events.append(e)
        }
        return events
    }
}
#endif
