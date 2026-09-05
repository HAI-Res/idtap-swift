// Section editing: TrajSelectPanel.vue updatePhraseDivType (the section-start toggle with its
// sectionCatGrid / adHocSectionCatGrid bookkeeping) and SectionLabelEditor.vue (top level,
// exclusive choices within a category group, ad-hoc fields).

import Foundation

public extension Piece {

    /// The section number of phrase `phraseIdx` on `track` (its index among the section starts).
    func sectionIndex(track: Int, phraseIdx: Int) -> Int? {
        guard sectionStartsGridComputed.indices.contains(track) else { return nil }
        return sectionStartsGridComputed[track].firstIndex(of: phraseIdx)
    }

    /// Makes the division before `phraseIdx` a section start (or a plain phrase division),
    /// inserting or removing the matching categorisation and ad-hoc entries so the three grids
    /// stay index-aligned. Phrase 0 always starts a section.
    mutating func setSectionStart(track: Int, phraseIdx: Int, _ isSection: Bool) throws {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        if phraseIdx == 0 && !isSection { throw EditError.notEditable("the first phrase always starts a section") }
        while sectionCatGrid.count <= track { sectionCatGrid.append([]) }
        while adHocSectionCatGrid.count <= track { adHocSectionCatGrid.append([]) }
        let wasSection = phraseGrid[track][phraseIdx].isSectionStart == true
        // The web first repairs the ad-hoc grid's length against the section count.
        let numSections = sectionStartsGridComputed[track].count
        while adHocSectionCatGrid[track].count < numSections { adHocSectionCatGrid[track].append([]) }
        if adHocSectionCatGrid[track].count > numSections { adHocSectionCatGrid[track].removeSubrange(numSections...) }
        while sectionCatGrid[track].count < numSections { sectionCatGrid[track].append(Piece.initSecCategorization()) }
        if sectionCatGrid[track].count > numSections { sectionCatGrid[track].removeSubrange(numSections...) }

        let oldIdx = wasSection ? sectionIndex(track: track, phraseIdx: phraseIdx) : nil
        phraseGrid[track][phraseIdx].isSectionStart = isSection
        if isSection && !wasSection, let newIdx = sectionIndex(track: track, phraseIdx: phraseIdx) {
            sectionCatGrid[track].insert(Piece.initSecCategorization(), at: min(newIdx, sectionCatGrid[track].count))
            adHocSectionCatGrid[track].insert([], at: min(newIdx, adHocSectionCatGrid[track].count))
        } else if !isSection && wasSection, let oldIdx {
            if sectionCatGrid[track].indices.contains(oldIdx) { sectionCatGrid[track].remove(at: oldIdx) }
            if adHocSectionCatGrid[track].indices.contains(oldIdx) { adHocSectionCatGrid[track].remove(at: oldIdx) }
        }
    }

    /// The category groups whose choices are exclusive (SectionLabelEditor's four selectors).
    static let sectionChoiceGroups = ["Alap", "Composition Type", "Comp.-section/Tempo", "Tala"]

    /// SectionLabelEditor `updateTopLevel`: resets the categorisation, sets the flag the top
    /// level implies (Pre-Chiz Alap, Improvisation, Other) and records the top level.
    mutating func setSectionTopLevel(track: Int, sectionIdx: Int, _ topLevel: String) throws {
        try requireSection(track: track, sectionIdx: sectionIdx)
        var cat = Piece.initSecCategorization().objectValue!
        for key in ["Pre-Chiz Alap", "Improvisation", "Other"] where key == topLevel {
            cat[key] = .object([key: .bool(true)])
        }
        cat["Top Level"] = .string(topLevel)
        sectionCatGrid[track][sectionIdx] = .object(cat)
    }

    /// `updateCompositionType` / `updateSection_Tempo` / `updateTala` / `updateAlapType`: one
    /// choice true within its group, the rest false. `group` must be one of
    /// `sectionChoiceGroups` and `choice` a key of that group.
    mutating func setSectionChoice(track: Int, sectionIdx: Int, group: String, choice: String) throws {
        try requireSection(track: track, sectionIdx: sectionIdx)
        guard Piece.sectionChoiceGroups.contains(group) else { throw EditError.notEditable("no section group \(group)") }
        guard var cat = sectionCatGrid[track][sectionIdx].objectValue,
              var g = cat[group]?.objectValue ?? Piece.initSecCategorization()[group]?.objectValue,
              g[choice] != nil else {
            throw EditError.notEditable("no choice \(choice) in \(group)")
        }
        for k in g.keys { g[k] = .bool(k == choice) }
        cat[group] = .object(g)
        sectionCatGrid[track][sectionIdx] = .object(cat)
    }

    /// `updateAdHocField`: sets field `index`, growing the list with empty strings as needed.
    mutating func setAdHocSectionField(track: Int, sectionIdx: Int, index: Int, _ value: String) throws {
        try requireSection(track: track, sectionIdx: sectionIdx)
        while adHocSectionCatGrid.count <= track { adHocSectionCatGrid.append([]) }
        while adHocSectionCatGrid[track].count <= sectionIdx { adHocSectionCatGrid[track].append([]) }
        while adHocSectionCatGrid[track][sectionIdx].count <= index { adHocSectionCatGrid[track][sectionIdx].append("") }
        adHocSectionCatGrid[track][sectionIdx][index] = value
    }

    /// `removeLastAdHocField`: drops the last field when there is more than one.
    mutating func removeLastAdHocSectionField(track: Int, sectionIdx: Int) throws {
        try requireSection(track: track, sectionIdx: sectionIdx)
        guard adHocSectionCatGrid.indices.contains(track), adHocSectionCatGrid[track].indices.contains(sectionIdx),
              adHocSectionCatGrid[track][sectionIdx].count > 1 else { return }
        adHocSectionCatGrid[track][sectionIdx].removeLast()
    }

    private func requireSection(track: Int, sectionIdx: Int) throws {
        guard sectionCatGrid.indices.contains(track), sectionCatGrid[track].indices.contains(sectionIdx) else {
            throw EditError.notEditable("no section \(sectionIdx) on track \(track)")
        }
    }
}
