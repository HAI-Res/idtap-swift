// Phrase — a span of the transcription: per string a list of trajectories, plus chikari strums,
// groups and categorisation. Ported from `src/ts/model/phrase.ts`.
//
// The main string (`trajectoryGrid[0]`) is the phrase's timing authority. Everything else —
// durTot, durArray, each trajectory's startTime and num — is derived from it, which is why
// `reset()` exists and why `Piece.ensureStringSynchronization` reconciles the second string
// against it rather than the other way round.

import Foundation

public struct Phrase: Equatable, Sendable {

    /// The empty structured-categorisation tree a new phrase starts with. Kept as JSON because
    /// it is a pure label bag the model never reasons about, and modelling it would guarantee
    /// drift the moment someone adds a category on the web.
    public static func initPhraseCategorization() -> JSONValue {
        .object([
            "Phrase": .object([
                "Mohra": false, "Mukra": false, "Asthai": false, "Antara": false,
                "Manjha": false, "Abhog": false, "Sanchari": false, "Jhala": false,
            ]),
            "Elaboration": .object([
                "Vistar": false, "Barhat": false, "Prastar": false, "Bol Banao": false,
                "Bol Alap": false, "Bol Bandt": false, "Behlava": false, "Gat-kari": false,
                "Tan (Sapat)": false, "Tan (Gamak)": false, "Laykari": false, "Tihai": false,
                "Chakradar": false,
            ]),
            "Vocal Articulation": .object([
                "Bol": false, "Non-Tom": false, "Tarana": false, "Aakar": false, "Sargam": false,
            ]),
            "Instrumental Articulation": .object(["Bol": false, "Non-Bol": false]),
            "Incidental": .object([
                "Talk/Conversation": false, "Praise ('Vah')": false, "Tuning": false, "Pause": false,
            ]),
        ])
    }

    /// strings[0] is the main string, strings[1] the jor / second string. Always at least two.
    public var trajectoryGrid: [[Trajectory]]
    /// One chikari map per track, keyed by phrase-relative time ("0.00", "1.5").
    public var chikariGrid: [[String: Chikari]]
    public var instrumentation: [String]
    public var groupsGrid: [[Group]]
    public var categorizationGrid: [JSONValue]
    public var adHocCategorizationGrid: [String]
    public var raga: Raga?
    public var durTot: Double?
    public var durArray: [Double]?
    public var startTime: Double?
    public var pieceIdx: Int?
    public var uniqueId: String
    public var isSectionStart: Bool?
    /// PROP-8: the syllable tier of this phrase, on row 0. nil = the key is absent (not healed
    /// yet); [] = healed, no syllables. See `SyllableTier.swift`.
    public var syllables: [Syllable]?
    public var extra: [String: JSONValue]

    /// A `syllables` value this build can't read (null, or not a list of objects), kept
    /// verbatim in `extra`. Such a phrase is off-limits to the tier: never healed, filled,
    /// re-homed into or projected, so the stored value goes back out unchanged.
    public var hasUnreadableSyllables: Bool { extra["syllables"] != nil }

    public init(trajectories: [Trajectory] = [],
                durTot: Double? = nil,
                durArray: [Double]? = nil,
                chikaris: [String: Chikari] = [:],
                raga: Raga? = nil,
                startTime: Double? = nil,
                trajectoryGrid: [[Trajectory]]? = nil,
                chikariGrid: [[String: Chikari]]? = nil,
                instrumentation: [String] = ["Sitar"],
                groupsGrid: [[Group]]? = nil,
                categorizationGrid: [JSONValue]? = nil,
                uniqueId: String? = nil,
                adHocCategorizationGrid: [String]? = nil,
                isSectionStart: Bool? = nil,
                syllables: [Syllable]? = nil,
                extra: [String: JSONValue] = [:]) {
        self.uniqueId = uniqueId ?? UUID().uuidString
        self.syllables = syllables
        self.startTime = startTime
        self.raga = raga
        self.extra = extra

        if var grid = trajectoryGrid {
            while grid.count < 2 { grid.append([]) }
            self.trajectoryGrid = grid
        } else {
            self.trajectoryGrid = [trajectories, []]
        }

        if var grid = chikariGrid {
            while grid.count < instrumentation.count { grid.append([:]) }
            if grid.count > instrumentation.count { grid.removeSubrange(instrumentation.count...) }
            self.chikariGrid = grid
        } else {
            self.chikariGrid = [chikaris] + Array(repeating: [:], count: Swift.max(instrumentation.count - 1, 0))
        }

        self.instrumentation = instrumentation
        self.groupsGrid = groupsGrid ?? instrumentation.map { _ in [] }
        self.adHocCategorizationGrid = adHocCategorizationGrid ?? []
        self.isSectionStart = isSectionStart
        self.categorizationGrid = []
        self.pieceIdx = nil
        self.durTot = nil
        self.durArray = nil

        if self.trajectoryGrid[0].isEmpty {
            self.durTot = durTot ?? 1
            self.durArray = durArray ?? []
        } else {
            durTotFromTrajectories()
            durArrayFromTrajectories()
            // A stored durTot/durArray that disagrees with the trajectories rescales them; in
            // ordinary data both were derived from the same trajectories, so the ratios are 1.
            // DIVERGENCE (deliberate): phrase.ts compares by reference and so always rescales,
            // by a ratio a few ULPs off 1 — which is why a re-save there is not byte-stable.
            // Here a disagreement within 1e-9 relative is no disagreement at all.
            if let durTot, let current = self.durTot, current != 0,
               !Phrase.nearlyEqual(current, durTot) {
                for i in self.trajectoryGrid[0].indices {
                    self.trajectoryGrid[0][i].durTot = self.trajectoryGrid[0][i].durTot * durTot / current
                }
                self.durTot = durTot
            }
            if let durArray, let current = self.durArray,
               !(durArray.count == current.count && zip(durArray, current).allSatisfy { Phrase.nearlyEqual($0, $1) }) {
                for i in self.trajectoryGrid[0].indices
                where i < durArray.count && i < current.count && current[i] != 0 {
                    self.trajectoryGrid[0][i].durTot = self.trajectoryGrid[0][i].durTot * durArray[i] / current[i]
                }
                self.durArray = durArray
                durTotFromTrajectories()
            }
        }

        assignStartTimes()
        assignTrajNums()

        var cats = categorizationGrid ?? []
        if cats.isEmpty {
            cats = self.trajectoryGrid.map { _ in Phrase.initPhraseCategorization() }
        }
        // Heal categorisations saved before "Bol Alap" existed.
        if cats.first?["Elaboration"]?["Bol Alap"] == nil {
            cats = cats.map { cat in
                guard var obj = cat.objectValue,
                      var elab = obj["Elaboration"]?.objectValue else { return cat }
                elab["Bol Alap"] = .bool(false)
                obj["Elaboration"] = .object(elab)
                return .object(obj)
            }
        }
        self.categorizationGrid = cats
    }

    static func nearlyEqual(_ a: Double, _ b: Double, rel: Double = 1e-9) -> Bool {
        a == b || abs(a - b) <= rel * Swift.max(abs(a), abs(b))
    }

    // MARK: - Main-string shorthands

    public var trajectories: [Trajectory] {
        get { trajectoryGrid[0] }
        set { trajectoryGrid[0] = newValue }
    }

    public var chikaris: [String: Chikari] {
        get { chikariGrid.first ?? [:] }
        set { if chikariGrid.isEmpty { chikariGrid = [newValue] } else { chikariGrid[0] = newValue } }
    }

    // MARK: - Timing

    /// The main string is authoritative; a secondary string only sets the total when the main
    /// string is empty, so corrupt second-string data cannot stretch the piece's timeline.
    public mutating func durTotFromTrajectories() {
        let main = trajectoryGrid[0]
        if !main.isEmpty {
            durTot = main.reduce(0) { $0 + $1.durTot }
            return
        }
        durTot = trajectoryGrid.reduce(0.0) { best, trajs in
            trajs.isEmpty ? best : Swift.max(best, trajs.reduce(0) { $0 + $1.durTot })
        }
    }

    public mutating func durArrayFromTrajectories() {
        durTotFromTrajectories()
        if !trajectoryGrid[0].isEmpty, let total = durTot, total > 0 {
            durArray = trajectoryGrid[0].map { $0.durTot / total }
        } else {
            durArray = []
        }
    }

    public mutating func assignStartTimes() {
        if let durArray, let durTot {
            let starts = getStarts(durArray).map { $0 * durTot }
            for (i, s) in starts.enumerated() where i < trajectoryGrid[0].count {
                trajectoryGrid[0][i].startTime = s
            }
        }
        // Each string is then timed against its own total, which is what makes a polyphonic
        // second string line up when it happens to be shorter than the phrase.
        for stringIdx in 0..<Swift.min(2, trajectoryGrid.count) {
            let durs = trajectoryGrid[stringIdx].map(\.durTot)
            let total = durs.reduce(0, +)
            guard total > 0 else { continue }
            let starts = getStarts(durs.map { $0 / total }).map { $0 * total }
            for (i, s) in starts.enumerated() { trajectoryGrid[stringIdx][i].startTime = s }
        }
    }

    public mutating func assignTrajNums() {
        for stringIdx in trajectoryGrid.indices {
            for i in trajectoryGrid[stringIdx].indices { trajectoryGrid[stringIdx][i].num = i }
        }
    }

    public mutating func assignPhraseIdx() {
        for stringIdx in trajectoryGrid.indices {
            for i in trajectoryGrid[stringIdx].indices { trajectoryGrid[stringIdx][i].phraseIdx = pieceIdx }
        }
    }

    public mutating func reset() {
        durArrayFromTrajectories()
        assignStartTimes()
        assignPhraseIdx()
        assignTrajNums()
    }

    public mutating func updateFundamental(_ fundamental: Double) {
        for s in trajectoryGrid.indices {
            for i in trajectoryGrid[s].indices { trajectoryGrid[s][i].updateFundamental(fundamental) }
        }
    }

    /// Frequency at normalised position `x` across the phrase, or nil for an empty phrase.
    public func compute(_ x: Double, logScale: Bool = false) -> Double? {
        guard let durArray, !durArray.isEmpty else { return nil }
        let starts = getStarts(durArray)
        let index = findLastIndex(starts, where: { x >= $0 })
        guard index >= 0, index < trajectoryGrid[0].count, durArray[index] != 0 else { return nil }
        let innerX = (x - starts[index]) / durArray[index]
        return trajectoryGrid[0][index].compute(innerX, logScale: logScale)
    }

    /// Two or more silent trajectories in a row become one. The first one's uniqueId is kept so
    /// `toJSON → fromJSON → toJSON` stays byte-stable.
    public mutating func consolidateSilentTrajs() {
        func consolidate(_ trajs: [Trajectory]) -> [Trajectory] {
            var result: [Trajectory] = []
            var i = 0
            while i < trajs.count {
                let current = trajs[i]
                guard current.id == 12 else {
                    result.append(current)
                    i += 1
                    continue
                }
                var total = current.durTot
                var j = i + 1
                while j < trajs.count && trajs[j].id == 12 {
                    total += trajs[j].durTot
                    j += 1
                }
                // DIVERGENCE (deliberate): the reference rebuilds the silent trajectory from
                // scratch, so a vocal silence reloaded with the (stripped) instrumentation gains
                // a sitar pluck and the document is not byte-stable. Keep what it had.
                result.append(Trajectory(id: 12,
                                         pitches: [],
                                         durTot: total,
                                         articulations: current.articulations,
                                         fundID12: current.fundID12 ?? raga?.fundamental,
                                         instrumentation: current.instrumentation,
                                         groupId: current.groupId,
                                         uniqueId: current.uniqueId))
                i = j
            }
            return result
        }
        trajectoryGrid[0] = consolidate(trajectoryGrid[0])
        if trajectoryGrid.count > 1 && !trajectoryGrid[1].isEmpty {
            trajectoryGrid[1] = consolidate(trajectoryGrid[1])
        }
        reset()
    }

    // MARK: - Queries

    /// Indices of the non-silent trajectories that start a vocal label: the first of the phrase,
    /// one after a silence, one with a starting consonant, one after an ending consonant, or one
    /// whose vowel differs from the previous non-silent trajectory (phrase.ts `firstTrajIdxs`).
    public func firstTrajIdxs(stringIdx: Int = 0) -> [Int] {
        let trajs = trajectoryGrid.indices.contains(stringIdx) ? trajectoryGrid[stringIdx] : trajectories
        var idxs: [Int] = []
        var ct = 0
        var silentTrigger = false
        var lastVowel: String? = nil
        var endConsonantTrigger = false
        for (tIdx, traj) in trajs.enumerated() {
            if traj.id != 12 {
                if ct == 0 || silentTrigger || traj.startConsonant != nil || endConsonantTrigger
                    || traj.vowel != lastVowel {
                    idxs.append(tIdx)
                }
                ct += 1
                endConsonantTrigger = traj.endConsonant != nil
                lastVowel = traj.vowel
            }
            silentTrigger = traj.id == 12
        }
        return idxs
    }

    public func allPitches(repetition: Bool = true) -> [Pitch] {
        var out: [Pitch] = []
        for traj in trajectoryGrid[0] where traj.id != 12 { out.append(contentsOf: traj.pitches) }
        guard !repetition else { return out }
        return out.enumerated().filter { i, p in
            i == 0 || !(p.swara == out[i - 1].swara && p.oct == out[i - 1].oct && p.raised == out[i - 1].raised)
        }.map(\.element)
    }

    public func getGroupFromId(_ id: String) -> Group? {
        groupsGrid.flatMap { $0 }.first { $0.id == id }
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = [
        "durTot", "durArray", "chikaris", "startTime", "trajectoryGrid", "trajectories",
        "instrumentation", "groupsGrid", "categorizationGrid", "uniqueId",
        "adHocCategorizationGrid", "isSectionStart", "raga", "chikariGrid", "pieceIdx", "syllables",
    ]

    public static func fromJSON(_ obj: JSONValue,
                                ratios: Ratios? = nil,
                                fundamental: Double? = nil,
                                instrument: Instrument? = nil) -> Phrase {
        // Threaded context wins; a legacy phrase's own embedded raga is the fallback (PHRASE-2).
        let phraseRaga = obj["raga"].map(Raga.fromJSON)
        let r = ratios ?? phraseRaga?.stratifiedRatios
        let f = fundamental ?? phraseRaga?.fundamental

        let grid = obj.array("trajectoryGrid")?.map { row in
            (row.arrayValue ?? []).map { Trajectory.fromJSON($0, ratios: r, fundamental: f, instrument: instrument) }
        }
        let trajectories = obj.array("trajectories")?.map {
            Trajectory.fromJSON($0, ratios: r, fundamental: f, instrument: instrument)
        }

        func chikariMap(_ v: JSONValue?) -> [String: Chikari] {
            guard let o = v?.objectValue else { return [:] }
            return o.compactMapValues { $0.isNull ? nil : Chikari.fromJSON($0) }
        }

        // `syllables`: a list of objects. Anything else under that key is not a tier this
        // build can read, so it is kept verbatim (and the phrase counts as not healed).
        var extra = obj.extras(excluding: knownKeys)
        var syllables: [Syllable]? = nil
        if let raw = obj.objectValue?["syllables"] {
            if let list = raw.arrayValue, list.allSatisfy({ $0.objectValue != nil }) {
                syllables = list.compactMap { $0.objectValue.map(Syllable.init(json:)) }
            } else {
                extra["syllables"] = raw
            }
        }

        return Phrase(
            trajectories: trajectories ?? [],
            durTot: obj.double("durTot"),
            durArray: obj.doubles("durArray"),
            chikaris: chikariMap(obj["chikaris"]),
            raga: phraseRaga,
            startTime: obj.double("startTime"),
            trajectoryGrid: grid,
            chikariGrid: obj.array("chikariGrid")?.map { chikariMap($0) },
            instrumentation: obj.strings("instrumentation") ?? ["Sitar"],
            groupsGrid: obj.array("groupsGrid")?.map { row in
                (row.arrayValue ?? []).map(Group.fromJSON)
            },
            categorizationGrid: obj.array("categorizationGrid"),
            uniqueId: obj.string("uniqueId"),
            adHocCategorizationGrid: obj.strings("adHocCategorizationGrid"),
            isSectionStart: obj.bool("isSectionStart"),
            syllables: syllables,
            extra: extra
        )
    }

    /// `raga` is stripped — it is inherited from the piece (PHRASE-1).
    public func toJSON() -> JSONValue {
        var chikariObj: [String: JSONValue] = [:]
        for (k, c) in chikaris { chikariObj[k] = c.toJSON() }
        return jsonObject([
            ("durTot", .optional(durTot)),
            ("durArray", durArray.map { JSONValue.numbers($0) }),
            ("chikaris", .object(chikariObj)),
            ("startTime", .optional(startTime)),
            ("trajectoryGrid", .array(trajectoryGrid.map { row in
                .array(row.map { $0.toJSON() })
            })),
            ("instrumentation", .strings(instrumentation)),
            // Members always resolve against the main string: that is where Piece.fromJSON
            // reconnects them (`phrase.trajectoryGrid[0][t.num]`), whatever row they sit in.
            ("groupsGrid", .array(groupsGrid.map { groups in
                .array(groups.map { $0.toJSON(resolving: trajectoryGrid[0]) })
            })),
            ("categorizationGrid", .array(categorizationGrid)),
            ("uniqueId", .string(uniqueId)),
            ("adHocCategorizationGrid", .strings(adHocCategorizationGrid)),
            ("isSectionStart", .optional(isSectionStart)),
            ("syllables", syllables.map { list in .array(list.map { $0.toJSON() }) }),
        ], extra: extra)
    }
}
