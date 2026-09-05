// A human-readable summary of what differs between two versions of a piece, for the app's
// save conflict warning ("the server copy's dateModified moved under us").

import Foundation

public extension Piece {

    /// Lines describing every difference from `other` (the baseline), coarse to fine: document
    /// fields, raga, instrumentation, meters, per-track phrase counts and per-phrase changes
    /// (trajectories, chikaris, groups, categorisation, section starts), section
    /// categorisations, assemblages. Empty when the pieces are musically identical.
    func summaryOfDifferences(from other: Piece) -> [String] {
        var out: [String] = []
        func note(_ label: String, _ a: some Equatable, _ b: some Equatable) {
            if "\(a)" != "\(b)" { out.append("\(label): \(b) → \(a)") }
        }
        note("title", title, other.title)
        note("location", location, other.location)
        note("soloist", soloist ?? "", other.soloist ?? "")
        note("soloInstrument", soloInstrument ?? "", other.soloInstrument ?? "")
        note("audioID", audioID ?? "", other.audioID ?? "")
        if excerptRangeJSON?.serialized() != other.excerptRangeJSON?.serialized() { out.append("excerptRange changed") }
        note("instrumentation", instrumentation.map(\.rawValue), other.instrumentation.map(\.rawValue))
        note("trackTitles", trackTitles, other.trackTitles)
        if raga.name != other.raga.name { out.append("raga: \(other.raga.name) → \(raga.name)") }
        if raga.fundamental != other.raga.fundamental { out.append("fundamental: \(other.raga.fundamental) → \(raga.fundamental)") }
        if raga.ruleSet != other.raga.ruleSet { out.append("raga rule set changed (\(other.raga.sargamLetters.joined()) → \(raga.sargamLetters.joined()))") }
        if raga.ratios != other.raga.ratios || raga.tuning != other.raga.tuning { out.append("raga tuning changed") }
        if let d = durTot, let od = other.durTot, abs(d - od) > 1e-9 { out.append("duration: \(od) → \(d)") }

        // Meters, matched by id.
        let myMeters = Dictionary(meters.map { ($0.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
        let theirMeters = Dictionary(other.meters.map { ($0.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, m) in theirMeters where myMeters[id] == nil { out.append("meter at \(m.startTime) s removed") }
        for (id, m) in myMeters where theirMeters[id] == nil { out.append("meter at \(m.startTime) s added") }
        for (id, m) in myMeters {
            guard let o = theirMeters[id] else { continue }
            var what: [String] = []
            if m.startTime != o.startTime { what.append("start \(o.startTime) → \(m.startTime)") }
            if m.tempo != o.tempo { what.append("tempo \(o.tempo) → \(m.tempo)") }
            if m.repetitions != o.repetitions { what.append("cycles \(o.repetitions) → \(m.repetitions)") }
            if m.hierarchy != o.hierarchy { what.append("hierarchy changed") }
            if m.realTimes != o.realTimes { what.append("pulses moved") }
            if m.allPulses.map(\.corporeal) != o.allPulses.map(\.corporeal) { what.append("visible range changed") }
            if !what.isEmpty { out.append("meter at \(o.startTime) s: " + what.joined(separator: ", ")) }
        }

        // Tracks and phrases.
        for t in 0..<max(phraseGrid.count, other.phraseGrid.count) {
            guard phraseGrid.indices.contains(t), other.phraseGrid.indices.contains(t) else {
                out.append("track \(t) " + (phraseGrid.indices.contains(t) ? "added" : "removed"))
                continue
            }
            let mine = phraseGrid[t], theirs = other.phraseGrid[t]
            if mine.count != theirs.count { out.append("track \(t): \(theirs.count) → \(mine.count) phrases") }
            let theirById = Dictionary(theirs.map { ($0.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
            let myIds = Set(mine.map(\.uniqueId))
            for (p, ph) in theirs.enumerated() where !myIds.contains(ph.uniqueId) {
                out.append("track \(t) phrase \(p + 1) (at \(fmt(ph.startTime))) removed")
            }
            for (p, ph) in mine.enumerated() {
                guard let o = theirById[ph.uniqueId] else {
                    out.append("track \(t) phrase \(p + 1) (at \(fmt(ph.startTime))) added")
                    continue
                }
                var what: [String] = []
                if abs((ph.startTime ?? 0) - (o.startTime ?? 0)) > 1e-9 { what.append("moved from \(fmt(o.startTime))") }
                if abs((ph.durTot ?? 0) - (o.durTot ?? 0)) > 1e-9 { what.append("duration \(fmt(o.durTot)) → \(fmt(ph.durTot))") }
                for s in 0..<max(ph.trajectoryGrid.count, o.trajectoryGrid.count) {
                    let a = ph.trajectoryGrid.indices.contains(s) ? ph.trajectoryGrid[s] : []
                    let b = o.trajectoryGrid.indices.contains(s) ? o.trajectoryGrid[s] : []
                    if a.map(Piece.trajectoryFingerprint) != b.map(Piece.trajectoryFingerprint) {
                        what.append(s == 0 ? "trajectories" : "string \(s + 1) trajectories")
                    }
                }
                if ph.chikaris.keys.sorted() != o.chikaris.keys.sorted() { what.append("chikaris") }
                if ph.groupsGrid.map({ $0.map(\.trajectoryUniqueIds) }) != o.groupsGrid.map({ $0.map(\.trajectoryUniqueIds) }) { what.append("groups") }
                if ph.categorizationGrid != o.categorizationGrid || ph.adHocCategorizationGrid != o.adHocCategorizationGrid { what.append("categorisation") }
                if (ph.isSectionStart == true) != (o.isSectionStart == true) { what.append(ph.isSectionStart == true ? "now starts a section" : "no longer starts a section") }
                if !what.isEmpty { out.append("track \(t) phrase \(p + 1) (at \(fmt(ph.startTime))): " + what.joined(separator: ", ")) }
            }
        }
        if sectionCatGrid != other.sectionCatGrid || adHocSectionCatGrid != other.adHocSectionCatGrid { out.append("section categorisations changed") }
        if assemblageDescriptors.map({ $0.serialized() }) != other.assemblageDescriptors.map({ $0.serialized() }) { out.append("assemblages changed") }
        return out
    }

    /// Everything that changes what a trajectory sounds or looks like.
    static func trajectoryFingerprint(_ t: Trajectory) -> String {
        let pitches = t.pitches.map { "\($0.swara)/\($0.oct)/\($0.raised)/\($0.logOffset)" }.joined(separator: ",")
        let arts = t.articulations.keys.sorted().map { "\($0)=\(t.articulations[$0]!.name)" }.joined(separator: ",")
        return "\(t.id)|\(t.durTot)|\(t.durArray ?? [])|\(pitches)|\(t.slope)|\(arts)|\(t.vowel ?? "")|\(t.startConsonant ?? "")|\(t.endConsonant ?? "")|\(t.vibObj)|\(t.automation?.values.map { "\($0.normTime):\($0.value)" } ?? [])"
    }

    private func fmt(_ t: Double?) -> String {
        guard let t else { return "?" }
        return String(format: "%.2f s", t)
    }
}
