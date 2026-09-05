// The analyzer's query engine (src/js/query.ts): a Query selects segments of a track — phrases,
// groups, or sequences of trajectories — whose content matches a category with a designator,
// then `Query.multiple` intersects or unions several. Pure over a Piece; nothing fetches.

import Foundation

public enum QueryCategory: String, Sendable, CaseIterable {
    case trajectoryID, pitch, vowel, startingConsonant, endingConsonant, anyConsonant
    case pitchSequenceStrict, pitchSequenceLoose, trajSequenceStrict, trajSequenceLoose
    case sectionTopLevel, alapSection, compType, compSecTempo, tala
    case phraseType, elaborationType, vocalArtType, instArtType, incidental
}

public enum QueryDesignator: String, Sendable, CaseIterable { case includes, excludes, startsWith, endsWith }

public enum QuerySegmentation: String, Sendable, CaseIterable {
    case phrase, group, sequenceOfTrajectories, connectedSequenceOfTrajectories
}

/// What identifies a matched segment: the phrase index, the group id, or the first trajectory.
public enum QueryIdentifier: Hashable, Sendable, CustomStringConvertible {
    case phrase(Int)
    case group(String)
    case trajectory(phraseIdx: Int, trajIdx: Int)

    /// The reference's `JSON.stringify` of the identifier, used to match across queries.
    public var description: String {
        switch self {
        case .phrase(let p): return String(p)
        case .group(let g): return "\"\(g)\""
        case .trajectory(let p, let t): return "{\"phraseIdx\":\(p),\"trajIdx\":\(t)}"
        }
    }
}

public struct QueryAnswer: Equatable, Sendable {
    public var trajectories: [Trajectory]
    public var identifier: QueryIdentifier
    public var title: String
    public var startTime: Double
    public var endTime: Double
    public var duration: Double
    public var segmentation: QuerySegmentation
}

/// One query's parameters (shared/types.ts QueryType + the constructor's extras).
public struct QueryOptions: Equatable, Sendable {
    public var segmentation: QuerySegmentation = .phrase
    public var designator: QueryDesignator = .includes
    public var category: QueryCategory = .trajectoryID
    public var pitch: Pitch? = nil
    public var sequenceLength: Int? = nil
    public var trajectoryID: Int? = nil
    public var vowel: String? = nil
    public var consonant: String? = nil
    public var maxDur: Double = 60
    public var minDur: Double = 0
    public var pitchSequence: [Pitch]? = nil
    public var trajIdSequence: [Int]? = nil
    public var sectionTopLevel: String? = nil
    public var alapSection: String? = nil
    public var compType: String? = nil
    public var compSecTempo: String? = nil
    public var tala: String? = nil
    public var phraseType: String? = nil
    public var elaborationType: String? = nil
    public var vocalArtType: String? = nil
    public var instArtType: String? = nil
    public var incidental: String? = nil
    public var instrumentIdx: Int = 0
    public init() {}
}

public enum QueryError: Error, Equatable, CustomStringConvertible {
    case message(String)
    public var description: String { if case .message(let m) = self { return m }; return "" }
}

// MARK: - Sequence helpers (query.ts:24-79)

/// Every index where `sequence` occurs contiguously in `longer`.
public func findSequenceIndexes(_ sequence: [Int], _ longer: [Int]) -> [Int] {
    guard let first = sequence.first, let start = longer.firstIndex(of: first) else { return [] }
    var out: [Int] = []
    func matches(at i: Int) -> Bool {
        for j in 1..<max(sequence.count, 1) where longer.indices.contains(i + j) == false || longer[i + j] != sequence[j] { return false }
        return true
    }
    if matches(at: start) { out.append(start) }
    for i in (start + 1)..<max(longer.count, start + 1) where longer[i] == first && matches(at: i) { out.append(i) }
    return out
}

/// Whether `sequence` occurs in order (not necessarily contiguously) in `longer`, with the
/// positions of its first and last matched elements.
public func testLooseSequenceIndexes(_ sequence: [Int], _ longer: [Int]) -> (truth: Bool, firstIdx: Int?, lastIdx: Int?) {
    var ct = 0
    var firstIdx: Int? = nil
    for (i, el) in longer.enumerated() {
        if ct < sequence.count, el == sequence[ct] {
            if ct == 0 { firstIdx = i }
            ct += 1
        }
        if ct > sequence.count - 1 { return (true, firstIdx, i) }
    }
    return (false, firstIdx, nil)
}

// MARK: - Query

public struct Query: Sendable {
    public let piece: Piece
    public let options: QueryOptions
    /// The matched segments, each a list of trajectories.
    public private(set) var trajectories: [[Trajectory]] = []
    public private(set) var identifiers: [QueryIdentifier] = []
    public private(set) var startTimes: [Double] = []
    /// The reference always queries with repetition off in `allPitches` (it never sets it).
    public let repetition = false

    public var stringifiedIdentifiers: [String] { identifiers.map(\.description) }
    public var instrumentIdx: Int { options.instrumentIdx }

    public init(piece: Piece, options: QueryOptions = QueryOptions()) throws {
        self.piece = piece
        self.options = options
        let o = options
        guard piece.phraseGrid.indices.contains(o.instrumentIdx) else { throw QueryError.message("no track \(o.instrumentIdx)") }
        if o.segmentation == .sequenceOfTrajectories && o.sequenceLength == nil {
            throw QueryError.message("sequenceLength is required when type is sequenceOfTrajectories")
        }
        let inst = piece.instrumentation.indices.contains(o.instrumentIdx) ? piece.instrumentation[o.instrumentIdx] : .sitar
        var sectionQuery = false
        switch o.category {
        case .pitch: if o.pitch == nil { throw QueryError.message("Pitch is required when category is pitch") }
        case .trajectoryID: if o.trajectoryID == nil { throw QueryError.message("trajectoryID is required, category is trajectoryID") }
        case .vowel:
            if !inst.isVocal { throw QueryError.message("category vowel is only for vocal instruments") }
            if o.vowel == nil { throw QueryError.message("vowel is required when category is vowel") }
        case .startingConsonant, .endingConsonant, .anyConsonant:
            if !inst.isVocal { throw QueryError.message("category consonant is only for vocal instruments") }
            if o.consonant == nil { throw QueryError.message("consonant is required when category is consonant") }
        case .pitchSequenceStrict, .pitchSequenceLoose: if o.pitchSequence == nil { throw QueryError.message("pitchSequence is required") }
        case .trajSequenceStrict, .trajSequenceLoose: if o.trajIdSequence == nil { throw QueryError.message("trajIdSequence is required") }
        case .sectionTopLevel: if o.sectionTopLevel == nil { throw QueryError.message("sectionTopLevel is required") }; sectionQuery = true
        case .alapSection: if o.alapSection == nil { throw QueryError.message("alapSection is required") }; sectionQuery = true
        case .compType: if o.compType == nil { throw QueryError.message("compType is required") }; sectionQuery = true
        case .compSecTempo: if o.compSecTempo == nil { throw QueryError.message("compSecTempo is required") }; sectionQuery = true
        case .tala: if o.tala == nil { throw QueryError.message("tala is required") }; sectionQuery = true
        default: break
        }
        if sectionQuery {
            if o.designator == .endsWith || o.designator == .startsWith {
                throw QueryError.message("sectionTopLevel cannot be used with startsWith or endsWith")
            }
            if o.segmentation == .sequenceOfTrajectories || o.segmentation == .connectedSequenceOfTrajectories {
                throw QueryError.message("sectionTopLevel cannot be used with segmentation \(o.segmentation.rawValue)")
            }
        }
        switch o.segmentation {
        case .phrase: phraseFilter()
        case .group: groupFilter()
        case .sequenceOfTrajectories: sequenceOfTrajectoriesFilter()
        case .connectedSequenceOfTrajectories: connectedSequenceOfTrajectoriesFilter()
        }
        filterByDuration()
        startTimes = trajectories.map { trajs in
            let phrase = piece.phraseGrid[o.instrumentIdx][trajs[0].phraseIdx ?? 0]
            return (trajs[0].startTime ?? 0) + (phrase.startTime ?? 0)
        }
    }

    // MARK: Segments

    private var phrases: [Phrase] { piece.phraseGrid[options.instrumentIdx] }

    private mutating func phraseFilter() {
        var out: [[Trajectory]] = []
        var ids: [QueryIdentifier] = []
        for phrase in phrases where matches(phrase.trajectories, pitchesOf: phrase.allPitches(repetition: repetition),
                                             phraseIdx: phrase.pieceIdx ?? 0) {
            out.append(phrase.trajectories)
            ids.append(.phrase(phrase.pieceIdx ?? 0))
        }
        trajectories = out
        identifiers = ids
    }

    /// Groups live on `groupsGrid[instrumentIdx]` of each phrase (as the reference reads them)
    /// and resolve to the main string's trajectories.
    private mutating func groupFilter() {
        var out: [[Trajectory]] = []
        var ids: [QueryIdentifier] = []
        for (pIdx, phrase) in phrases.enumerated() {
            let gIdx = options.instrumentIdx
            guard phrase.groupsGrid.indices.contains(gIdx) else { continue }
            let byId = Dictionary(phrase.trajectoryGrid[0].map { ($0.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
            for group in phrase.groupsGrid[gIdx] {
                let trajs = group.trajectoryUniqueIds.compactMap { byId[$0] }
                guard !trajs.isEmpty else { continue }
                var pitches = trajs.filter { $0.id != 12 }.flatMap(\.pitches)
                if !repetition { pitches = Query.dedupe(pitches) }
                if matches(trajs, pitchesOf: pitches, phraseIdx: pIdx) {
                    out.append(trajs)
                    ids.append(.group(group.id))
                }
            }
        }
        trajectories = out
        identifiers = ids
    }

    private mutating func sequenceOfTrajectoriesFilter() {
        let all = piece.allTrajectories(track: options.instrumentIdx)
        let len = options.sequenceLength ?? 1
        guard all.count >= len, len > 0 else { return }
        for i in 0...(all.count - len) {
            let seq = Array(all[i..<(i + len)])
            if matchesSequence(seq) {
                trajectories.append(seq)
                identifiers.append(.trajectory(phraseIdx: seq[0].phraseIdx ?? 0, trajIdx: seq[0].num ?? 0))
            }
        }
    }

    /// DIVERGENCE (deliberate): the reference only records a match for `trajSequenceLoose` (the
    /// push sits inside that branch); every category records here.
    private mutating func connectedSequenceOfTrajectoriesFilter() {
        let all = piece.allTrajectories(track: options.instrumentIdx)
        for seq in Query.splitBySilences(all) where matchesSequence(seq) {
            trajectories.append(seq)
            identifiers.append(.trajectory(phraseIdx: seq[0].phraseIdx ?? 0, trajIdx: seq[0].num ?? 0))
        }
    }

    static func splitBySilences(_ trajs: [Trajectory]) -> [[Trajectory]] {
        var out: [[Trajectory]] = [[]]
        for t in trajs {
            if t.id == 12 { out.append([]) } else { out[out.count - 1].append(t) }
        }
        return out.filter { !$0.isEmpty }
    }

    static func dedupe(_ pitches: [Pitch]) -> [Pitch] {
        var out: [Pitch] = []
        var last: Int? = nil
        for p in pitches where p.numberedPitch != last {
            out.append(p)
            last = p.numberedPitch
        }
        return out
    }

    private func matchesSequence(_ seq: [Trajectory]) -> Bool {
        var pitches = seq.flatMap(\.pitches)
        if !repetition { pitches = Query.dedupe(pitches) }
        return matches(seq, pitchesOf: pitches, phraseIdx: nil)
    }

    // MARK: Category tests

    private func matches(_ trajs: [Trajectory], pitchesOf pitches: [Pitch], phraseIdx: Int?) -> Bool {
        let o = options
        let nPitches = pitches.map(\.numberedPitch)
        switch o.category {
        case .pitch: return pitchDiff(o.pitch!, nPitches)
        case .trajectoryID: return trajIDDiff(o.trajectoryID!, trajs)
        case .vowel: return stringDiff(o.vowel!, trajs.map(\.vowel), allowEndsWith: true)
        case .startingConsonant: return stringDiff(o.consonant!, trajs.map(\.startConsonant), allowEndsWith: false)
        case .endingConsonant: return stringDiff(o.consonant!, trajs.map(\.endConsonant), allowEndsWith: false)
        case .anyConsonant: return stringDiff(o.consonant!, trajs.flatMap { [$0.startConsonant, $0.endConsonant] }, allowEndsWith: false)
        case .pitchSequenceStrict: return strictSeqDiff(o.pitchSequence!.map(\.numberedPitch), nPitches, pitchStyle: true)
        case .pitchSequenceLoose: return looseSeqDiff(o.pitchSequence!.map(\.numberedPitch), nPitches)
        case .trajSequenceStrict: return strictSeqDiff(o.trajIdSequence!, trajs.map(\.id), pitchStyle: false)
        case .trajSequenceLoose: return looseSeqDiff(o.trajIdSequence!, trajs.map(\.id))
        case .sectionTopLevel, .alapSection, .compType, .compSecTempo, .tala:
            guard let pIdx = phraseIdx else { return false }
            return sectionDiff(pIdx)
        case .phraseType, .elaborationType, .vocalArtType, .instArtType, .incidental:
            guard let pIdx = phraseIdx else { return false }
            return phraseLabelDiff(pIdx)
        }
    }

    private func pitchDiff(_ pitch: Pitch, _ nPitches: [Int]) -> Bool {
        let n = pitch.numberedPitch
        switch options.designator {
        case .includes: return nPitches.contains(n)
        case .excludes: return !nPitches.contains(n)
        case .startsWith: return nPitches.first == n
        case .endsWith: return nPitches.last == n
        }
    }

    /// Strict sequences: pitch sequences test `startsWith`/`endsWith` element-wise, trajectory
    /// sequences through the first found index — as the reference does.
    private func strictSeqDiff(_ seq: [Int], _ full: [Int], pitchStyle: Bool) -> Bool {
        switch options.designator {
        case .includes: return !findSequenceIndexes(seq, full).isEmpty
        case .excludes: return findSequenceIndexes(seq, full).isEmpty
        case .startsWith:
            if pitchStyle { return seq.enumerated().allSatisfy { i, p in full.indices.contains(i) && full[i] == p } }
            return findSequenceIndexes(seq, full).first == 0
        case .endsWith:
            let start = full.count - seq.count
            if pitchStyle { return seq.enumerated().allSatisfy { i, p in full.indices.contains(start + i) && full[start + i] == p } }
            return findSequenceIndexes(seq, full).first == start
        }
    }

    private func looseSeqDiff(_ seq: [Int], _ full: [Int]) -> Bool {
        let r = testLooseSequenceIndexes(seq, full)
        switch options.designator {
        case .includes: return r.truth
        case .excludes: return !r.truth
        case .startsWith: return r.truth && r.firstIdx == 0
        case .endsWith: return r.truth && r.lastIdx == full.count - 1
        }
    }

    private func trajIDDiff(_ id: Int, _ trajs: [Trajectory]) -> Bool {
        switch options.designator {
        case .includes: return trajs.contains { $0.id == id }
        case .excludes: return !trajs.contains { $0.id == id }
        case .startsWith: return trajs.first?.id == id
        case .endsWith: return trajs.last?.id == id
        }
    }

    /// Vowels support every designator; consonants have no `endsWith` in the reference.
    private func stringDiff(_ target: String, _ values: [String?], allowEndsWith: Bool) -> Bool {
        switch options.designator {
        case .includes: return values.contains(target)
        case .excludes: return !values.contains(target)
        case .startsWith: return values.first == target
        case .endsWith: return allowEndsWith && values.last == target
        }
    }

    /// piece.ts `sIdxFromPIdx`: the section a phrase belongs to.
    public func sectionIndex(ofPhrase pIdx: Int) -> Int {
        let ss = piece.sectionStartsGridComputed[options.instrumentIdx]
        return (ss.lastIndex { pIdx >= $0 }) ?? 0
    }

    private func sectionCategorization(_ pIdx: Int) -> JSONValue? {
        let sIdx = sectionIndex(ofPhrase: pIdx)
        guard piece.sectionCatGrid.indices.contains(options.instrumentIdx),
              piece.sectionCatGrid[options.instrumentIdx].indices.contains(sIdx) else { return nil }
        return piece.sectionCatGrid[options.instrumentIdx][sIdx]
    }

    private func sectionDiff(_ pIdx: Int) -> Bool {
        guard let cat = sectionCategorization(pIdx) else { return false }
        let o = options
        var value: Bool
        switch o.category {
        case .sectionTopLevel: value = cat["Top Level"]?.stringValue == o.sectionTopLevel
        case .alapSection: value = cat["Alap"]?[o.alapSection!]?.boolValue ?? false
        case .compType: value = cat["Composition Type"]?[o.compType!]?.boolValue ?? false
        case .compSecTempo: value = cat["Comp.-section/Tempo"]?[o.compSecTempo!]?.boolValue ?? false
        case .tala: value = cat["Tala"]?[o.tala!]?.boolValue ?? false
        default: return false
        }
        if o.designator == .excludes { value = !value }
        return value
    }

    private func phraseLabelDiff(_ pIdx: Int) -> Bool {
        guard phrases.indices.contains(pIdx), let cat = phrases[pIdx].categorizationGrid.first else { return false }
        let o = options
        var value: Bool
        switch o.category {
        case .phraseType: value = cat["Phrase"]?[o.phraseType!]?.boolValue ?? false
        case .elaborationType: value = cat["Elaboration"]?[o.elaborationType!]?.boolValue ?? false
        case .vocalArtType: value = cat["Vocal Articulation"]?[o.vocalArtType!]?.boolValue ?? false
        case .instArtType: value = cat["Instrumental Articulation"]?[o.instArtType!]?.boolValue ?? false
        case .incidental: value = cat["Incidental"]?[o.incidental!]?.boolValue ?? false
        default: return false
        }
        if o.designator == .excludes { value = !value }
        return value
    }

    private func span(of trajs: [Trajectory]) -> (start: Double, end: Double) {
        let first = phrases[trajs[0].phraseIdx ?? 0]
        let last = phrases[trajs[trajs.count - 1].phraseIdx ?? 0]
        let start = (trajs[0].startTime ?? 0) + (first.startTime ?? 0)
        let end = (trajs[trajs.count - 1].endTime ?? 0) + (last.startTime ?? 0)
        return (start, end)
    }

    private mutating func filterByDuration() {
        var keep: [Int] = []
        for (i, trajs) in trajectories.enumerated() where !trajs.isEmpty {
            let s = span(of: trajs)
            let d = s.end - s.start
            if d <= options.maxDur && d >= options.minDur { keep.append(i) }
        }
        trajectories = keep.map { trajectories[$0] }
        identifiers = keep.map { identifiers[$0] }
    }

    // MARK: Answers

    public var queryAnswers: [QueryAnswer] {
        trajectories.enumerated().map { tIdx, trajs in
            let s = span(of: trajs)
            let startPhrase = phrases[trajs[0].phraseIdx ?? 0]
            let pIdxStr = String((startPhrase.pieceIdx ?? 0) + 1)
            var title = ""
            switch options.segmentation {
            case .phrase:
                title = "Phrase " + pIdxStr
            case .group:
                var groupIdx = -1
                if let gid = trajs[0].groupId, let g0 = startPhrase.groupsGrid.first {
                    groupIdx = g0.firstIndex { $0.id == gid } ?? -1
                }
                title = "Phrase \(pIdxStr) Group \(groupIdx)"
            case .sequenceOfTrajectories, .connectedSequenceOfTrajectories:
                var seen: [Int] = []
                for t in trajs { let p = t.phraseIdx ?? 0; if !seen.contains(p) { seen.append(p) } }
                let firstT = (trajs[0].num ?? 0) + 1, lastT = (trajs[trajs.count - 1].num ?? 0) + 1
                if seen.count == 1 {
                    title = "Phrase \(seen[0] + 1) Traj \(firstT)-\(lastT)"
                } else {
                    title = "Phrase \(seen[0] + 1) Traj \(firstT) - Phrase \(seen[seen.count - 1] + 1) Traj \(lastT) "
                }
            }
            return QueryAnswer(trajectories: trajs, identifier: identifiers[tIdx], title: title,
                               startTime: s.start, endTime: s.end, duration: s.end - s.start,
                               segmentation: options.segmentation)
        }
    }

    // MARK: Multiple

    public struct MultipleResult: Equatable, Sendable {
        public var trajectories: [[Trajectory]]
        public var identifiers: [QueryIdentifier]
        public var answers: [QueryAnswer]
    }

    /// query.ts `Query.multiple`: runs each query with the shared segmentation, sequence length,
    /// duration bounds and track; with `every` the segments present in ALL answers (in the first
    /// query's order), otherwise the union sorted by start time.
    public static func multiple(piece: Piece, queries: [QueryOptions], segmentation: QuerySegmentation = .phrase,
                                sequenceLength: Int? = nil, minDur: Double = 0, maxDur: Double = 60,
                                every: Bool = true, instrumentIdx: Int = 0) throws -> MultipleResult {
        guard !queries.isEmpty else { throw QueryError.message("No queries provided") }
        let answers = try queries.map { q -> Query in
            var o = q
            o.segmentation = segmentation
            o.sequenceLength = sequenceLength
            o.minDur = minDur
            o.maxDur = maxDur
            o.instrumentIdx = instrumentIdx
            return try Query(piece: piece, options: o)
        }
        if every {
            var ids = answers[0].stringifiedIdentifiers
            for a in answers.dropFirst() {
                let common = a.stringifiedIdentifiers.filter { ids.contains($0) }
                ids = common.isEmpty ? [] : common
            }
            let first = answers[0]
            let idxs = ids.compactMap { first.stringifiedIdentifiers.firstIndex(of: $0) }
            let qa = first.queryAnswers
            return MultipleResult(trajectories: idxs.map { first.trajectories[$0] },
                                  identifiers: idxs.map { first.identifiers[$0] },
                                  answers: idxs.map { qa[$0] })
        }
        var seen: [String] = []
        var items: [(traj: [Trajectory], id: QueryIdentifier, answer: QueryAnswer, start: Double)] = []
        for a in answers {
            let qa = a.queryAnswers
            for (i, sid) in a.stringifiedIdentifiers.enumerated() where !seen.contains(sid) {
                seen.append(sid)
                items.append((a.trajectories[i], a.identifiers[i], qa[i], a.startTimes[i]))
            }
        }
        items.sort { $0.start < $1.start }
        return MultipleResult(trajectories: items.map(\.traj), identifiers: items.map(\.id), answers: items.map(\.answer))
    }
}
