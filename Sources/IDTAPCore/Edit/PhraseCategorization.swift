// Phrase categorisation editing as PhraseLabelEditor.vue does it: five groups of independent
// checkboxes on `categorizationGrid[0]` (shared/types.ts PhraseCatType), plus the free-text
// ad-hoc categories.

import Foundation

public enum PhraseCategoryGroup: String, CaseIterable, Sendable {
    case phrase = "Phrase"
    case elaboration = "Elaboration"
    case vocalArticulation = "Vocal Articulation"
    case instrumentalArticulation = "Instrumental Articulation"
    case incidental = "Incidental"

    /// The keys of the group, in the reference's order.
    public var keys: [String] {
        switch self {
        case .phrase: return ["Mohra", "Mukra", "Asthai", "Antara", "Manjha", "Abhog", "Sanchari", "Jhala"]
        case .elaboration: return ["Vistar", "Barhat", "Prastar", "Bol Banao", "Bol Alap", "Bol Bandt", "Behlava",
                                   "Gat-kari", "Tan (Sapat)", "Tan (Gamak)", "Laykari", "Tihai", "Chakradar"]
        case .vocalArticulation: return ["Bol", "Non-Tom", "Tarana", "Aakar", "Sargam"]
        case .instrumentalArticulation: return ["Bol", "Non-Bol"]
        case .incidental: return ["Talk/Conversation", "Praise ('Vah')", "Tuning", "Pause"]
        }
    }
}

public extension Phrase {

    /// The categorisation the editor reads and writes (`categorizationGrid[0]`), healed to the
    /// full shape when a legacy document lacks a group.
    var phraseCategorization: JSONValue {
        get { categorizationGrid.first ?? Phrase.initPhraseCategorization() }
        set { if categorizationGrid.isEmpty { categorizationGrid = [newValue] } else { categorizationGrid[0] = newValue } }
    }

    func phraseCategory(_ group: PhraseCategoryGroup, _ key: String) -> Bool {
        phraseCategorization[group.rawValue]?[key]?.boolValue ?? false
    }

    /// Every key of the group that is set.
    func activePhraseCategories(_ group: PhraseCategoryGroup) -> [String] {
        group.keys.filter { phraseCategory(group, $0) }
    }

    /// Sets one checkbox; unknown keys throw and change nothing.
    mutating func setPhraseCategory(_ group: PhraseCategoryGroup, _ key: String, _ value: Bool) throws {
        guard group.keys.contains(key) else { throw EditError.notEditable("no \(group.rawValue) category \(key)") }
        var cat = phraseCategorization.objectValue ?? Phrase.initPhraseCategorization().objectValue!
        var g = cat[group.rawValue]?.objectValue ?? Phrase.initPhraseCategorization()[group.rawValue]!.objectValue!
        g[key] = .bool(value)
        cat[group.rawValue] = .object(g)
        phraseCategorization = .object(cat)
    }

    mutating func clearPhraseCategories(_ group: PhraseCategoryGroup) {
        for key in group.keys { try? setPhraseCategory(group, key, false) }
    }

    /// PhraseLabelEditor `updateAdHocField`: sets field `index`, growing with empty strings.
    mutating func setAdHocCategory(index: Int, _ value: String) {
        while adHocCategorizationGrid.count <= index { adHocCategorizationGrid.append("") }
        adHocCategorizationGrid[index] = value
    }

    mutating func addAdHocCategory(_ value: String) { adHocCategorizationGrid.append(value) }

    /// `removeLastAdHocField`: drops the last field when more than one remains.
    mutating func removeLastAdHocCategory() {
        if adHocCategorizationGrid.count > 1 { adHocCategorizationGrid.removeLast() }
    }
}

public extension Piece {
    mutating func setPhraseCategory(track: Int, phraseIdx: Int, _ group: PhraseCategoryGroup, _ key: String, _ value: Bool) throws {
        try requirePhrase(track: track, phraseIdx: phraseIdx)
        try phraseGrid[track][phraseIdx].setPhraseCategory(group, key, value)
    }

    mutating func clearPhraseCategories(track: Int, phraseIdx: Int, _ group: PhraseCategoryGroup) throws {
        try requirePhrase(track: track, phraseIdx: phraseIdx)
        phraseGrid[track][phraseIdx].clearPhraseCategories(group)
    }

    mutating func setAdHocPhraseCategory(track: Int, phraseIdx: Int, index: Int, _ value: String) throws {
        try requirePhrase(track: track, phraseIdx: phraseIdx)
        phraseGrid[track][phraseIdx].setAdHocCategory(index: index, value)
    }

    mutating func removeLastAdHocPhraseCategory(track: Int, phraseIdx: Int) throws {
        try requirePhrase(track: track, phraseIdx: phraseIdx)
        phraseGrid[track][phraseIdx].removeLastAdHocCategory()
    }

    func requirePhrase(track: Int, phraseIdx: Int) throws {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
    }
}
