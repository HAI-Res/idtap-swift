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

public extension Piece {

    /// The piece's tradition: an absent `system` is Hindustani. nil for a phonology the app
    /// does not offer (kept as it is; it can't be switched from here).
    var tradition: Tradition? { Tradition(phonology: TranscriptionSystem.phonology(system)) }

    /// Whether the legacy vowel and consonant editors are shown in the UI: only on pieces with
    /// no `system`. With a system set, Hindi included, syllables are the way to edit phonemes,
    /// and that editor is not built in Swift yet (Jon, 2026-11-13). The model functions stay
    /// usable on hindi-urdu pieces (`legacyPhonemeEditorsAvailable`).
    var legacyPhonemeEditorsShown: Bool { system == nil }

    /// Why the piece cannot be switched to `tradition`, or nil when it can. Switching between
    /// packs is refused once a vocal track holds phonemes in the old one: the legacy Hindi
    /// fields (which no other pack projects, so they would be erased on the next save), or a
    /// non-empty syllable tier (whose keys the new pack does not know). There is no removing a
    /// tradition: a piece that names one keeps one.
    func traditionChangeRefusal(to tradition: Tradition) -> String? {
        let current = TranscriptionSystem.phonology(system)
        if current == tradition.phonology { return nil }
        for k in phraseGrid.indices where isVocalTrack(k) {
            let tier = phraseGrid[k].contains { !($0.syllables ?? []).isEmpty }
            let name = k < trackTitles.count && !trackTitles[k].isEmpty ? "“\(trackTitles[k])”" : "track \(k + 1)"
            if tier {
                return "\(name) already has syllables in the \(current) phoneme set; switching to \(tradition.label) would leave them unreadable."
            }
            if tradition != .hindustani, trackHasPhonetics(k) {
                return "\(name) has Hindi vowels and consonants; \(tradition.label) does not use them, so the next save would erase them."
            }
        }
        return nil
    }

    /// Sets the tradition: `system.phonology` becomes its pack, other components stay. Choosing
    /// Hindustani on a piece without a system sets it explicitly (`hindi-urdu`), which turns the
    /// syllable tier on: the heal is persisted now, so the next save writes the syllables.
    mutating func setTradition(_ tradition: Tradition) throws {
        if let reason = traditionChangeRefusal(to: tradition) { throw EditError.notEditable(reason) }
        if system != nil, TranscriptionSystem.phonology(system) == tradition.phonology { return }
        var obj = system?.json.objectValue ?? [:]
        obj["phonology"] = .string(tradition.phonology)
        system = TranscriptionSystem(json: .object(obj))
        persistHealedSyllables()
        applySyllableProjection()
        recordSyllableCoverage()
    }
}
