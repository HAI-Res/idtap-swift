import Foundation
import IDTAPScore
import IDTAPCanvas
import IDTAPCore

/// What the app needs from a decoded transcription. IDTAPCore produces the pieces; this
/// adapter isolates the app from Core's types.
struct LoadedPiece {
    var title: String
    var duration: Double
    var fundamental: Double
    var tracks: [LoadedTrack]
    var score: Score
    var display: DisplayPiece
    /// Pitch range to show initially (log2 Hz), from the raga's fundamental ± octaves.
    var initialLogFreqRange: ClosedRange<Double>
    /// How far the view may scroll in pitch (log2 Hz).
    var pitchLimits: ClosedRange<Double>
    /// The piece covers only this range of the recording (seconds into the file). Musical time
    /// 0 is `start`; the spectrogram and melograph are cropped and shifted to match.
    var excerpt: (start: Double, end: Double)?
    /// The Core model behind this piece (nil for the synthetic demo). Edits mutate it and call
    /// `LoadedPiece.make(from:)` again.
    var model: Piece?
    /// Core's display description, kept so edits can use `DisplayDescription.update`.
    var description: DisplayDescription?
}

extension LoadedPiece {
    /// The web's opening view (EditorComponent / Renderer.vue): the first `initViewDur` 20 s,
    /// across the default pitch range Sa−1.1…Sa+2.1 oct at `initYScale` 2, scrolled so the
    /// middle of the pitches sung in that window is in the middle (`resetYScroll`).
    static let openingSeconds = 20.0

    static func pitchLimits(sa: Double) -> ClosedRange<Double> { (sa - 1.1)...(sa + 2.1) }

    static func openingPitchWindow(_ display: DisplayPiece, sa: Double) -> ClosedRange<Double> {
        let limits = pitchLimits(sa: sa)
        let span = (limits.upperBound - limits.lowerBound) / 2
        var lo = Double.infinity, hi = -Double.infinity
        for t in display.trajectories where !t.isSilent {
            guard let start = t.points.first?.t, start >= 0, start <= openingSeconds else { continue }
            for p in t.points where p.lf.isFinite { lo = min(lo, p.lf); hi = max(hi, p.lf) }
        }
        let mid = lo <= hi ? (lo + hi) / 2 : sa
        let bottom = min(max(mid - span / 2, limits.lowerBound), limits.upperBound - span)
        return bottom...(bottom + span)
    }
}

struct LoadedTrack: Identifiable {
    var id: Int
    var name: String
    var instrument: ScoreInstrument?
    var hasSecondString: Bool
    var hasChikari: Bool
}

protocol PieceProvider: Sendable {
    /// `json` is the raw transcription document; `ragaRules` the raw `/getRaagRule` response
    /// (may be nil when offline). Applies the web editor's load order: graft rules, then
    /// Piece.fromJSON with healing, then build Score and display description.
    func load(json: Data, ragaRules: Data?) throws -> LoadedPiece
}

/// The real loader over IDTAPCore.
struct DefaultPieceProvider: PieceProvider {
    func load(json: Data, ragaRules: Data?) throws -> LoadedPiece {
        let obj: JSONValue
        do { obj = try JSONValue.parse(json) } catch {
            throw PieceProviderError.invalidDocument("\(error)")
        }
        let rules: JSONValue? = ragaRules.flatMap { try? JSONValue.parse($0) }
        let piece = Piece.fromJSON(obj, ragaRules: rules)
        return LoadedPiece.make(from: piece)
    }
}

extension LoadedPiece {
    /// Derive everything the app shows and plays from a Core piece.
    /// `reusingScore`: keep this playback score instead of rebuilding it (a live drag preview,
    /// which is drawn but never played; the score is about half the rebuild's cost).
    static func make(from piece: Piece, previous: DisplayDescription? = nil,
                     changedTrack: Int? = nil, changedPhrases: Set<Int>? = nil,
                     reusingScore: Score? = nil) -> LoadedPiece {
        let score = reusingScore ?? ScoreBuilder.build(piece)
        let description: DisplayDescription
        if let prev = previous, let t = changedTrack {
            // No phrase list means the caller does not know what moved: redo the whole track.
            let phrases = changedPhrases ?? Set(piece.phraseGrid.indices.contains(t) ? piece.phraseGrid[t].indices : 0..<0)
            description = DisplayDescription.update(prev, for: piece, track: t, changedPhrases: phrases)
        } else {
            description = DisplayDescription.build(piece)
        }
        let fundamental = piece.raga.fundamental
        let duration = max(piece.durTot ?? 0, score.duration, description.duration)
        let tracks = piece.instrumentation.enumerated().map { i, inst -> LoadedTrack in
            let name = i < piece.trackTitles.count && !piece.trackTitles[i].isEmpty
                ? piece.trackTitles[i] : inst.rawValue
            let st = i < score.tracks.count ? score.tracks[i] : nil
            return LoadedTrack(id: i, name: name,
                               instrument: st?.instrument ?? ScoreBuilder.voice(for: inst),
                               hasSecondString: (st?.strings.count ?? 1) > 1,
                               hasChikari: st?.chikari != nil)
        }
        let lf = log2(max(fundamental, 20))
        let excerpt: (start: Double, end: Double)? = piece.excerptRange.flatMap { $0.end > $0.start ? $0 : nil }
        let display = DisplayAdapter.displayPiece(from: description)
        return LoadedPiece(title: piece.title, duration: duration, fundamental: fundamental,
                           tracks: tracks, score: score, display: display,
                           initialLogFreqRange: LoadedPiece.openingPitchWindow(display, sa: lf),
                           pitchLimits: LoadedPiece.pitchLimits(sa: lf),
                           excerpt: excerpt, model: piece, description: description)
    }
}

/// How syllable text is shown: as written (Devanagari, Chinese characters, …) or in Latin letters.
/// Shared by every window, like the pitch-name setting. Latin is a transliteration by the system
/// (Devanagari म -> ma, बाबुल -> bābula); text already in Latin letters is unchanged.
enum SyllableScript: String {
    case written, latin
    static let key = "studio.swara.idtap.syllableScript"
    static var stored: SyllableScript {
        get { SyllableScript(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .written }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
    static func latin(_ s: String) -> String { s.applyingTransform(.toLatin, reverse: false) ?? s }
}

enum DisplayAdapter {
    /// `notation` names the sargam labels and the pitch-axis lines (Display ▸ Pitch Names);
    /// Core writes the web's Latin sargam, which stays where a label has no pitch.
    static func displayPiece(from d: DisplayDescription, notation: PitchNotation = .stored,
                             syllables: SyllableScript = .stored) -> DisplayPiece {
        let latin = notation == PitchNotation(system: .sargam, language: .latin)
            || (notation.system == .sargam && notation.resolvedLanguage() == .latin)
        return DisplayPiece(
            duration: d.duration,
            trajectories: d.trajectories.map {
                DisplayTrajectory(id: $0.id, track: $0.track, string: $0.string,
                                  points: $0.points.map { SIMDPoint(t: $0.t, lf: $0.lf) },
                                  trajectoryID: $0.trajectoryID, isSilent: $0.isSilent)
            },
            sargamLines: d.sargamLines.map { l in
                SargamLine(logFreq: l.logFreq, label: latin ? l.label : (l.pitch.map { notation.name($0, octave: true) } ?? l.label), rank: l.rank)
            },
            markers: d.markers.map { m in
                var text = !latin && m.kind == .sargamLabel ? (m.pitch.map { notation.name($0) } ?? m.text) : m.text
                // the syllable's own romanization (jyutping for Cantonese) before the system's transliteration
                if m.kind == .syllable, syllables == .latin { text = m.romanization ?? text.map(SyllableScript.latin) }
                return DisplayMarker(kind: kind(m.kind), time: m.time, logFreq: m.logFreq, text: text, layer: m.layer, string: m.string, position: m.position, trajectoryID: m.trajectoryID, phraseIdx: m.phraseIdx)
            })
    }

    static func kind(_ k: DisplayDescription.Marker.Kind) -> DisplayMarker.Kind {
        switch k {
        case .pluck: return .pluck
        case .dampen: return .dampen
        case .hammerOn: return .hammerOn
        case .hammerOff: return .hammerOff
        case .slide: return .slide
        case .krintin: return .krintin
        case .chikari: return .chikari
        case .phraseDivision: return .phraseDivision
        case .sectionStart: return .sectionStart
        case .meterPulse: return .meterPulse
        case .sargamLabel: return .sargamLabel
        case .vowel: return .vowel
        case .consonant: return .consonant
        case .bol: return .bol
        case .syllable: return .syllable
        }
    }
}

enum PieceProviderError: LocalizedError {
    case invalidDocument(String)
    var errorDescription: String? {
        switch self {
        case .invalidDocument(let s): return "Invalid transcription: \(s)"
        }
    }
}
