import Foundation
import IDTAPScore
import IDTAPCanvas
import IDTAPCore

/// What the app needs from a decoded transcription. IDTAPCore produces the pieces; this
/// adapter isolates the app from Core's types so the shell compiles against the stub and the
/// integrator only touches `DefaultPieceProvider` when Core lands.
struct LoadedPiece {
    var title: String
    var duration: Double
    var fundamental: Double
    var tracks: [LoadedTrack]
    var score: Score
    var display: DisplayPiece
    /// Pitch range to show initially (log2 Hz), from the raga's fundamental ± octaves.
    var initialLogFreqRange: ClosedRange<Double>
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
    /// (may be nil when offline). Must apply the web editor's load order: graft rules, then
    /// Piece.fromJSON with healing, then build Score and display description.
    func load(json: Data, ragaRules: Data?) throws -> LoadedPiece
}

/// Replaced by the integrator once IDTAPCore's Piece, ScoreBuilder and DisplayDescription
/// exist. Until then the app can sign in and browse, and opening a piece reports the gap.
struct DefaultPieceProvider: PieceProvider {
    func load(json: Data, ragaRules: Data?) throws -> LoadedPiece {
        throw PieceProviderError.coreNotIntegrated
    }
}

enum PieceProviderError: LocalizedError {
    case coreNotIntegrated
    case invalidDocument(String)
    var errorDescription: String? {
        switch self {
        case .coreNotIntegrated: return "The model package is not integrated yet (IDTAPCore \(IDTAPCore.version))."
        case .invalidDocument(let s): return "Invalid transcription: \(s)"
        }
    }
}
