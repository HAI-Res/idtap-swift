import Foundation
import IDTAPScore
import IDTAPCanvas
import IDTAPAPI

/// A synthetic piece so the shell can be exercised without sign-in or the model package:
/// a Yaman-ish sitar line at Sa = 246 Hz with plucks, a chikari strum per phrase, a tintal
/// grid, and matching display data. Plainly marked as a demo in the UI.
enum DemoPiece {
    static let summary = TranscriptionSummary(
        id: "demo", title: "Demo piece (synthetic)", audioID: nil,
        instrumentation: ["Sitar"], ragaName: "Yaman", userID: nil, dateModified: nil, canEdit: false)
    /// A second synthetic piece (the same music), so two windows can show two pieces.
    static let second = TranscriptionSummary(
        id: "demo-2", title: "Demo piece 2 (synthetic)", audioID: nil,
        instrumentation: ["Sitar"], ragaName: "Yaman", userID: nil, dateModified: nil, canEdit: false)
    static func isDemo(_ id: String) -> Bool { id == summary.id || id == second.id }

    static func make() -> LoadedPiece {
        let sa = 246.0
        // Yaman ratios (12-TET): S R G M# P D N
        let degrees: [(String, Double)] = [("S", 1), ("R", pow(2, 2 / 12.0)), ("G", pow(2, 4 / 12.0)),
                                           ("M", pow(2, 6 / 12.0)), ("P", pow(2, 7 / 12.0)),
                                           ("D", pow(2, 9 / 12.0)), ("N", pow(2, 11 / 12.0))]
        // IDTAP_DEMO_DURATION stretches the demo for performance checks (a long concert piece).
        let duration = ProcessInfo.processInfo.environment["IDTAP_DEMO_DURATION"].flatMap(Double.init).map { max($0, 10) } ?? 60.0
        var segments: [ScoreSegment] = []
        var trajectories: [DisplayTrajectory] = []
        var markers: [DisplayMarker] = []
        var strums: [ChikariStrum] = []
        var t = 0.5
        var n = 0
        let phraseLen = 8.0
        while t + 2 < duration {
            if n % 4 == 0 {
                markers.append(DisplayMarker(kind: .phraseDivision, time: t))
                strums.append(ChikariStrum(time: t))
            }
            let a = degrees[n % degrees.count], b = degrees[(n + 2) % degrees.count]
            let oct = (n / 7) % 2 == 0 ? 0.0 : 1.0
            let f0 = sa * a.1 * pow(2, oct), f1 = sa * b.1 * pow(2, oct)
            let dur = 1.5
            // half-cosine glide from f0 to f1 (trajectory id 1), sampled at 5 ms
            let count = Int(dur / 0.005) + 1
            var lf = [Float](repeating: 0, count: count)
            var pts: [SIMDPoint] = []
            for i in 0..<count {
                let x = Double(i) / Double(count - 1)
                let piX = (cos(Double.pi * (x + 1)) / 2) + 0.5
                let v = log2(f0) + piX * (log2(f1) - log2(f0))
                lf[i] = Float(v)
                if i % 4 == 0 || i == count - 1 { pts.append(SIMDPoint(t: t + x * dur, lf: v)) }
            }
            segments.append(ScoreSegment(start: t, duration: dur, logFreq: lf,
                                         articulations: [ScoreArticulation(time: t, kind: .pluck, amplitude: 0.5)],
                                         fromSilence: true, toSilence: true, trajectoryID: 1))
            trajectories.append(DisplayTrajectory(id: "demo-\(n)", track: 0, string: 0, points: pts, trajectoryID: 1, isSilent: false))
            markers.append(DisplayMarker(kind: .pluck, time: t, logFreq: log2(f0)))
            markers.append(DisplayMarker(kind: .sargamLabel, time: t, logFreq: log2(f0), text: a.0))
            let gap = 0.5
            segments.append(ScoreSegment(start: t + dur, duration: gap, silent: true))
            t += dur + gap
            n += 1
            _ = phraseLen
        }
        // Tintal at 90 bpm from 0.5 s
        var pulses: [MeterPulse] = []
        var pt = 0.5
        var beat = 0
        while pt < duration {
            pulses.append(MeterPulse(time: pt, isVibhag: beat % 4 == 0))
            markers.append(DisplayMarker(kind: .meterPulse, time: pt, layer: beat % 4 == 0 ? 0 : 1))
            pt += 60.0 / 90.0
            beat += 1
        }
        let tuning = degrees.map { TuningTone(frequency: sa * $0.1, label: $0.0) }
        let chikari = ChikariPart(frequencies: [sa * 4, sa * 2, sa * pow(2, 7 / 12.0), sa * pow(2, 4 / 12.0)], strums: strums)
        let score = Score(duration: duration,
                          tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                              strings: [ScoreString(segments: segments)], chikari: chikari)],
                          meterPulses: pulses, tuningTones: tuning)
        var lines: [SargamLine] = []
        for o in -1...2 {
            for (i, d) in degrees.enumerated() {
                lines.append(SargamLine(logFreq: log2(sa * d.1) + Double(o), label: d.0, rank: i == 0 ? 0 : (i == 4 ? 1 : 2)))
            }
        }
        let display = DisplayPiece(duration: duration, trajectories: trajectories, sargamLines: lines, markers: markers)
        return LoadedPiece(title: summary.title, duration: duration, fundamental: sa,
                           tracks: [LoadedTrack(id: 0, name: "Sitar", instrument: .sitar, hasSecondString: false, hasChikari: true)],
                           score: score, display: display,
                           initialLogFreqRange: (log2(sa) - 1)...(log2(sa) + 2),
                           pitchLimits: LoadedPiece.pitchLimits(sa: log2(sa)), excerpt: nil, model: nil)
    }
}

/// Serves the demo piece for the demo summary and defers everything else to the wrapped
/// provider.
struct DemoAwarePieceProvider: PieceProvider {
    let inner: PieceProvider
    func load(json: Data, ragaRules: Data?) throws -> LoadedPiece {
        if json == DemoPiece.marker { return DemoPiece.make() }
        return try inner.load(json: json, ragaRules: ragaRules)
    }
}

extension DemoPiece {
    static let marker = Data("__idtap_demo__".utf8)
}

/// Client wrapper that answers the demo id locally and forwards everything else.
final class DemoAwareClient: IDTAPClientProtocol {
    let inner: IDTAPClientProtocol
    /// Local documents registered by id (the `--piece` flag), served without the network.
    var localDocuments: [String: Data] = [:]
    init(inner: IDTAPClientProtocol) { self.inner = inner }
    var baseURL: URL { inner.baseURL }
    var currentUser: SessionUser? { inner.currentUser }
    func signIn() async throws -> SessionUser { try await inner.signIn() }
    func signOut() async { await inner.signOut() }
    func transcriptions() async throws -> [TranscriptionSummary] { try await inner.transcriptions() }
    func transcriptionJSON(id: String) async throws -> Data {
        if DemoPiece.isDemo(id) { return DemoPiece.marker }
        if let d = localDocuments[id] { return d }
        // A transcription file in the local library ("On this Mac").
        if let url = LocalLibrary.url(forID: id), let data = try? Data(contentsOf: url),
           let obj = LocalLibrary.pieceObject(from: data),
           let piece = try? JSONSerialization.data(withJSONObject: obj) { return piece }
        return try await inner.transcriptionJSON(id: id)
    }
    func ragaRulesJSON(name: String) async throws -> Data { try await inner.ragaRulesJSON(name: name) }
    func audioRecordingJSON(id: String) async throws -> Data { try await inner.audioRecordingJSON(id: id) }
    func media(audioID: String, progress: ((Double) -> Void)?) async throws -> MediaBundle {
        try await inner.media(audioID: audioID, progress: progress)
    }
}
