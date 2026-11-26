// The Analyzer window's query settings (#20), as the web's QueryControls holds them: a
// segmentation shared by every query, how many queries and whether a segment must match Every
// one or Some, and per query a category, a designator and its value. Codable, so a set can be
// saved by name; `run` turns it into `Query.multiple`.

import Foundation

/// A pitch as a query names it: swara 0–6 (Sa…Ni), lowered or not, and an octave.
public struct QueryPitch: Codable, Hashable, Sendable {
    public var swara: Int
    public var raised: Bool
    public var oct: Int
    public init(swara: Int = 0, raised: Bool = true, oct: Int = 0) {
        self.swara = swara; self.raised = (swara == 0 || swara == 4) ? true : raised; self.oct = oct
    }
    public init(_ p: Pitch) { self.init(swara: p.swara, raised: p.raised, oct: p.oct) }

    /// The piece's own pitch (its Sa and tuning), so names and frequencies match the editor's.
    public func pitch(in raga: Raga) -> Pitch {
        Pitch(swara: swara, oct: oct, raised: raised, fundamental: raga.fundamental, ratios: raga.stratifiedRatios)
    }
}

/// One query of a set.
public struct QueryRowSpec: Codable, Hashable, Sendable {
    public var category: QueryCategory = .trajectoryID
    public var designator: QueryDesignator = .includes
    public var pitch = QueryPitch()
    public var pitchSequence: [QueryPitch] = [QueryPitch(), QueryPitch(swara: 1)]
    public var trajectoryID = 0
    public var trajIdSequence: [Int] = [0, 0]
    /// The label for the label categories (a phrase type, a tala, a section's top level…).
    public var label = ""
    public init() {}

    /// The categories the window offers (the web's list: no vowels or consonants).
    public static func categories(for segmentation: QuerySegmentation, vocal: Bool) -> [QueryCategory] {
        var out: [QueryCategory] = [.pitch, .pitchSequenceStrict, .pitchSequenceLoose,
                                    .trajectoryID, .trajSequenceStrict, .trajSequenceLoose]
        if segmentation == .phrase || segmentation == .group {
            out += [.sectionTopLevel, .alapSection, .compType, .compSecTempo, .tala,
                    .phraseType, .elaborationType, .incidental, vocal ? .vocalArtType : .instArtType]
        }
        return out
    }

    /// Section labels take only includes / excludes (the engine refuses the others).
    public static func designators(for category: QueryCategory) -> [QueryDesignator] {
        isSectionLabel(category) ? [.includes, .excludes] : QueryDesignator.allCases
    }

    public static func isSectionLabel(_ c: QueryCategory) -> Bool {
        [.sectionTopLevel, .alapSection, .compType, .compSecTempo, .tala].contains(c)
    }

    public static func isLabel(_ c: QueryCategory) -> Bool {
        isSectionLabel(c) || [.phraseType, .elaborationType, .vocalArtType, .instArtType, .incidental].contains(c)
    }

    /// The labels a label category can take, in the editor's order.
    public static func labels(for c: QueryCategory) -> [String] {
        func sectionKeys(_ group: String) -> [String] {
            (Piece.initSecCategorization()[group]?.objectValue ?? [:]).keys.sorted()
        }
        switch c {
        case .sectionTopLevel: return ["Pre-Chiz Alap", "Alap", "Composition", "Improvisation", "Other", "None"]
        case .alapSection: return sectionKeys("Alap")
        case .compType: return sectionKeys("Composition Type")
        case .compSecTempo: return sectionKeys("Comp.-section/Tempo")
        case .tala: return sectionKeys("Tala")
        case .phraseType: return PhraseCategoryGroup.phrase.keys
        case .elaborationType: return PhraseCategoryGroup.elaboration.keys
        case .vocalArtType: return PhraseCategoryGroup.vocalArticulation.keys
        case .instArtType: return PhraseCategoryGroup.instrumentalArticulation.keys
        case .incidental: return PhraseCategoryGroup.incidental.keys
        default: return []
        }
    }

    /// The engine's options for this row (segmentation, durations and track are set by the set).
    public func options(raga: Raga) -> QueryOptions {
        var o = QueryOptions()
        o.category = category
        o.designator = QueryRowSpec.designators(for: category).contains(designator) ? designator : .includes
        let value = label.isEmpty ? (QueryRowSpec.labels(for: category).first ?? "") : label
        switch category {
        case .pitch: o.pitch = pitch.pitch(in: raga)
        case .pitchSequenceStrict, .pitchSequenceLoose: o.pitchSequence = pitchSequence.map { $0.pitch(in: raga) }
        case .trajectoryID: o.trajectoryID = trajectoryID
        case .trajSequenceStrict, .trajSequenceLoose: o.trajIdSequence = trajIdSequence
        case .sectionTopLevel: o.sectionTopLevel = value
        case .alapSection: o.alapSection = value
        case .compType: o.compType = value
        case .compSecTempo: o.compSecTempo = value
        case .tala: o.tala = value
        case .phraseType: o.phraseType = value
        case .elaborationType: o.elaborationType = value
        case .vocalArtType: o.vocalArtType = value
        case .instArtType: o.instArtType = value
        case .incidental: o.incidental = value
        case .vowel: o.vowel = value
        case .startingConsonant, .endingConsonant, .anyConsonant: o.consonant = value
        }
        return o
    }

    /// What the row asks, in words ("includes Bend: Simple", "ends with Sa Re Ga").
    public func summary(raga: Raga) -> String {
        let d: String
        switch designator {
        case .includes: d = "includes"
        case .excludes: d = "excludes"
        case .startsWith: d = "starts with"
        case .endsWith: d = "ends with"
        }
        let value: String
        switch category {
        case .pitch: value = pitch.pitch(in: raga).octavedSargamLetter
        case .pitchSequenceStrict, .pitchSequenceLoose: value = pitchSequence.map { $0.pitch(in: raga).octavedSargamLetter }.joined(separator: " ")
        case .trajectoryID: value = Trajectory.names.indices.contains(trajectoryID) ? Trajectory.names[trajectoryID] : "\(trajectoryID)"
        case .trajSequenceStrict, .trajSequenceLoose:
            value = trajIdSequence.map { Trajectory.names.indices.contains($0) ? Trajectory.names[$0] : "\($0)" }.joined(separator: " → ")
        default: value = label.isEmpty ? (QueryRowSpec.labels(for: category).first ?? "") : label
        }
        return "\(d) \(value)"
    }
}

/// A whole query set, as saved and run.
public struct QuerySetSpec: Codable, Hashable, Sendable {
    public var segmentation: QuerySegmentation = .phrase
    public var sequenceLength = 3
    public var every = true
    public var minDur = 0.0
    public var maxDur = 60.0
    public var rows: [QueryRowSpec] = [QueryRowSpec()]
    public init() {}

    /// Rows whose category the segmentation doesn't allow fall back to the first allowed one.
    public func normalized(vocal: Bool) -> QuerySetSpec {
        var s = self
        let allowed = QueryRowSpec.categories(for: segmentation, vocal: vocal)
        for i in s.rows.indices {
            if !allowed.contains(s.rows[i].category) {
                // Vocal and instrumental articulation swap; anything else goes to the first.
                let swap: [QueryCategory: QueryCategory] = [.vocalArtType: .instArtType, .instArtType: .vocalArtType]
                s.rows[i].category = swap[s.rows[i].category].flatMap { allowed.contains($0) ? $0 : nil } ?? allowed[0]
            }
            if !QueryRowSpec.designators(for: s.rows[i].category).contains(s.rows[i].designator) { s.rows[i].designator = .includes }
            if QueryRowSpec.isLabel(s.rows[i].category), !QueryRowSpec.labels(for: s.rows[i].category).contains(s.rows[i].label) {
                s.rows[i].label = QueryRowSpec.labels(for: s.rows[i].category).first ?? ""
            }
        }
        s.minDur = max(0, s.minDur)
        s.maxDur = max(s.minDur, s.maxDur)
        s.sequenceLength = max(1, s.sequenceLength)
        return s
    }

    /// `Query.multiple` over one track of the piece.
    public func run(piece: Piece, track: Int) throws -> [QueryAnswer] {
        let vocal = piece.instrumentation.indices.contains(track) && piece.instrumentation[track].isVocal
        let s = normalized(vocal: vocal)
        let r = try Query.multiple(piece: piece, queries: s.rows.map { $0.options(raga: piece.raga) },
                                   segmentation: s.segmentation,
                                   sequenceLength: s.segmentation == .sequenceOfTrajectories ? s.sequenceLength : nil,
                                   minDur: s.minDur, maxDur: s.maxDur, every: s.every, instrumentIdx: track)
        return r.answers
    }
}

extension QueryCategory: Codable {}
extension QueryDesignator: Codable {}
extension QuerySegmentation: Codable {}

/// Named query sets kept on this Mac (the web keeps them on its server).
public struct SavedQuery: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var spec: QuerySetSpec
    public var saved: Date
    public init(id: UUID = UUID(), name: String, spec: QuerySetSpec, saved: Date = Date()) {
        self.id = id; self.name = name; self.spec = spec; self.saved = saved
    }
}

/// The saved query sets, as one JSON file.
public struct SavedQueryStore: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() -> [SavedQuery] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([SavedQuery].self, from: data)) ?? []
    }

    /// Saves under `name`, replacing a set already saved with that name.
    @discardableResult
    public func save(name: String, spec: QuerySetSpec) throws -> [SavedQuery] {
        var all = load()
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let i = all.firstIndex(where: { $0.name == trimmed }) {
            all[i].spec = spec; all[i].saved = Date()
        } else {
            all.append(SavedQuery(name: trimmed, spec: spec))
        }
        try write(all)
        return all
    }

    @discardableResult
    public func delete(id: UUID) throws -> [SavedQuery] {
        let all = load().filter { $0.id != id }
        try write(all)
        return all
    }

    private func write(_ all: [SavedQuery]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(all).write(to: url, options: .atomic)
    }
}

/// The matches as a CSV: one row per match, with what it holds.
public enum QueryResultsCSV {
    public static func make(_ answers: [QueryAnswer], piece: Piece) -> String {
        func esc(_ s: String) -> String { s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        var lines = ["match,title,start_s,end_s,duration_s,trajectories,pitches"]
        for (i, a) in answers.enumerated() {
            let trajs = a.trajectories.filter { $0.id != 12 }
            var pitches = trajs.flatMap(\.pitches)
            pitches = pitches.enumerated().filter { $0.offset == 0 || pitches[$0.offset - 1].numberedPitch != $0.element.numberedPitch }.map(\.element)
            let names = trajs.map { Trajectory.names.indices.contains($0.id) ? Trajectory.names[$0.id] : "\($0.id)" }.joined(separator: " | ")
            lines.append([String(i + 1), esc(a.title), String(format: "%.3f", a.startTime), String(format: "%.3f", a.endTime),
                          String(format: "%.3f", a.duration), esc(names),
                          esc(pitches.map(\.octavedSargamLetter).joined(separator: " "))].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
