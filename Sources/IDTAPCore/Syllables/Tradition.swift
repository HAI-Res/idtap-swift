// The transcription tradition a piece is written in, as the app offers it (Jon, 2026-11-13).
// It sets `Piece.system.phonology` (contract PROP-7); pitch is still a raga in every tradition
// for now, and the other system components are kept as they are.

import Foundation

public enum Tradition: String, CaseIterable, Identifiable, Sendable {
    case hindustani, cantonese, kurmanji

    public var id: String { rawValue }

    /// The phoneme pack (`system.phonology`) the tradition names.
    public var phonology: String {
        switch self {
        case .hindustani: return PhonemePack.legacyPackID
        case .cantonese: return "jyutping"
        case .kurmanji: return "kurmanji"
        }
    }

    public var label: String {
        switch self {
        case .hindustani: return "Hindustani"
        case .cantonese: return "Cantonese"
        case .kurmanji: return "Kurmanji"
        }
    }

    /// What the tradition calls the pitch set the piece is in. Underneath it is still a raga
    /// (the app's only pitch system so far); only the name shown changes.
    public var pitchSetLabel: String {
        switch self {
        case .hindustani: return "Raga"
        case .cantonese: return "Scale"
        case .kurmanji: return "Maqam"
        }
    }

    /// What the tradition calls the reference pitch the tuning is built on (`fundamental`).
    public var tonicLabel: String {
        switch self {
        case .hindustani: return "Sa"
        case .cantonese, .kurmanji: return "Tonic"
        }
    }

    public init?(phonology: String) {
        guard let t = Tradition.allCases.first(where: { $0.phonology == phonology }) else { return nil }
        self = t
    }

    /// The `system` a NEW piece of this tradition is created with. Hindustani leaves it
    /// absent, as every existing piece is.
    public var systemForNewPiece: TranscriptionSystem? {
        self == .hindustani ? nil : TranscriptionSystem(json: .object(["phonology": .string(phonology)]))
    }
}

/// What a tradition switch would remove: the vocal tracks holding phonemes the new tradition
/// can't keep. Nothing is refused; the app asks first (Raymond, 2026-11-15).
public struct TraditionChangeCost: Equatable, Sendable {
    public struct Track: Equatable, Sendable {
        public var index: Int
        public var name: String
        /// Trajectories with Hindi vowels or consonants (the legacy fields).
        public var hindiPhonemes: Int
        /// Syllables in the syllable tier.
        public var syllables: Int
    }
    public var tracks: [Track] = []
    public var isFree: Bool { tracks.isEmpty }

    /// "“Vocal” has 12 trajectories with Hindi vowels or consonants and 9 syllables".
    public var summary: String {
        tracks.map { t in
            var parts: [String] = []
            if t.hindiPhonemes > 0 { parts.append("\(t.hindiPhonemes) trajector\(t.hindiPhonemes == 1 ? "y" : "ies") with Hindi vowels or consonants") }
            if t.syllables > 0 { parts.append("\(t.syllables) syllable\(t.syllables == 1 ? "" : "s")") }
            return "\(t.name) has " + parts.joined(separator: " and ")
        }.joined(separator: "; ")
    }
}

public extension Piece {

    /// The piece's tradition: an absent `system` (or one without a phonology) is Hindustani.
    /// nil for a phonology the app does not offer.
    var tradition: Tradition? { Tradition(phonology: TranscriptionSystem.phonology(system)) }

    /// Whether the piece names its phoneme set, or leaves it to the default (Hindustani).
    var namesTradition: Bool { system?.json["phonology"] != nil }

    /// Whether the vowel and consonant editors are shown: on every Hindi (hindi-urdu) piece,
    /// whether or not it names its tradition. On a piece with a syllable tier they edit through
    /// the tier (Piece.setVowel). Other traditions have no editor in this app yet.
    var legacyPhonemeEditorsShown: Bool { legacyPhonemeEditorsAvailable }

    /// What switching to `tradition` (nil: back to not set, i.e. the Hindustani default)
    /// would remove. Staying in the same phoneme set costs nothing; changing it clears every
    /// vocal track's phonemes, since the old set's vowels and syllables mean nothing in the new
    /// one. Non-vocal tracks are never touched (a sitar's default `a` isn't text).
    func traditionChangeCost(to tradition: Tradition?) -> TraditionChangeCost {
        let from = TranscriptionSystem.phonology(system)
        let to = tradition?.phonology ?? PhonemePack.legacyPackID
        guard from != to else { return TraditionChangeCost() }
        var cost = TraditionChangeCost()
        for k in phraseGrid.indices where isVocalTrack(k) {
            let hindi = phraseGrid[k].reduce(0) { $0 + $1.trajectoryGrid[0].filter(SyllableTier.hasPhonetics).count }
            let syls = phraseGrid[k].reduce(0) { $0 + ($1.syllables?.count ?? $1.extra["syllables"]?.arrayValue?.count ?? 0) }
            guard hindi > 0 || syls > 0 else { continue }
            let name = k < trackTitles.count && !trackTitles[k].isEmpty ? "“\(trackTitles[k])”" : "Track \(k + 1)"
            cost.tracks.append(.init(index: k, name: name, hindiPhonemes: from == PhonemePack.legacyPackID ? hindi : 0, syllables: syls))
        }
        // A foreign tier's projected legacy fields aren't Hindi text; count the syllables only.
        cost.tracks = cost.tracks.filter { $0.hindiPhonemes > 0 || $0.syllables > 0 }
        return cost
    }

    /// Sets the tradition: `system.phonology` becomes its pack (nil removes it, back to the
    /// Hindustani default; `system` goes away when nothing else is in it), other components
    /// stay. A switch that would remove phonemes throws unless `clearingPhonemes`, which clears
    /// the vocal tracks' vowels, consonants and syllables first. Explicit Hindustani persists
    /// the heal, so the next save writes the syllables.
    mutating func setTradition(_ tradition: Tradition?, clearingPhonemes: Bool = false) throws {
        let cost = traditionChangeCost(to: tradition)
        if !cost.isFree, !clearingPhonemes {
            throw EditError.notEditable("switching would remove phonemes: \(cost.summary)")
        }
        let from = TranscriptionSystem.phonology(system)
        let to = tradition?.phonology ?? PhonemePack.legacyPackID
        if from != to { clearVocalPhonemes() }
        var obj = system?.json.objectValue ?? [:]
        if let tradition { obj["phonology"] = .string(tradition.phonology) } else { obj.removeValue(forKey: "phonology") }
        system = obj.isEmpty ? nil : TranscriptionSystem(json: .object(obj))
        guard system != nil else { return }
        persistHealedSyllables()
        applySyllableProjection()
        recordSyllableCoverage()
    }

    /// Clears every vocal track's vowels, consonants (and their articulations) and syllables.
    mutating func clearVocalPhonemes() {
        for k in phraseGrid.indices where isVocalTrack(k) {
            for p in phraseGrid[k].indices {
                phraseGrid[k][p].syllables = nil
                phraseGrid[k][p].extra.removeValue(forKey: "syllables")
                for s in phraseGrid[k][p].trajectoryGrid.indices {
                    for i in phraseGrid[k][p].trajectoryGrid[s].indices {
                        phraseGrid[k][p].trajectoryGrid[s][i].applyLegacy(LegacyFields(), pack: nil)
                    }
                }
            }
        }
    }
}
