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
    /// The piece covers only this range of the recording (seconds into the file). Musical time
    /// 0 is `start`; the spectrogram and melograph are cropped and shifted to match.
    var excerpt: (start: Double, end: Double)?
    /// The Core model behind this piece (nil for the synthetic demo). Edits mutate it and call
    /// `LoadedPiece.make(from:)` again.
    var model: Piece?
    /// Core's display description, kept so edits can use `DisplayDescription.update`.
    var description: DisplayDescription?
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
    static func make(from piece: Piece, previous: DisplayDescription? = nil,
                     changedTrack: Int? = nil, changedPhrases: Set<Int>? = nil) -> LoadedPiece {
        let score = ScoreBuilder.build(piece)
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
        return LoadedPiece(title: piece.title, duration: duration, fundamental: fundamental,
                           tracks: tracks, score: score,
                           display: DisplayAdapter.displayPiece(from: description),
                           initialLogFreqRange: (lf - 1)...(lf + 2), excerpt: excerpt, model: piece,
                           description: description)
    }
}

enum DisplayAdapter {
    static func displayPiece(from d: DisplayDescription) -> DisplayPiece {
        DisplayPiece(
            duration: d.duration,
            trajectories: d.trajectories.map {
                DisplayTrajectory(id: $0.id, track: $0.track, string: $0.string,
                                  points: $0.points.map { SIMDPoint(t: $0.t, lf: $0.lf) },
                                  trajectoryID: $0.trajectoryID, isSilent: $0.isSilent)
            },
            sargamLines: d.sargamLines.map { SargamLine(logFreq: $0.logFreq, label: $0.label, rank: $0.rank) },
            markers: d.markers.map {
                DisplayMarker(kind: kind($0.kind), time: $0.time, logFreq: $0.logFreq, text: $0.text, layer: $0.layer, string: $0.string, position: $0.position, trajectoryID: $0.trajectoryID, phraseIdx: $0.phraseIdx)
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
