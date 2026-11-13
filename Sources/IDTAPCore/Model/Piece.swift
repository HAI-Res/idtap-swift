// Piece — the whole transcription: per track a list of phrases, plus the raga, the meters and
// the document metadata. Ported from `src/ts/model/piece.ts`.
//
// `fromJSON` is not a decoder, it is a HEALING pipeline: the same document can be twelve years
// of format apart from the one next to it, so the loader migrates legacy shapes, reconnects
// groups, repairs a known articulation mistake, consolidates silence and synchronises the second
// string — in that exact order, because each step depends on the one before.

import Foundation

public struct ExplicitPermissions: Equatable, Sendable {
    public var edit: [String]
    public var view: [String]
    public var publicView: Bool

    public init(edit: [String] = [], view: [String] = [], publicView: Bool = true) {
        self.edit = edit
        self.view = view
        self.publicView = publicView
    }

    public static func fromJSON(_ obj: JSONValue) -> ExplicitPermissions {
        ExplicitPermissions(edit: obj.strings("edit") ?? [],
                            view: obj.strings("view") ?? [],
                            publicView: obj.bool("publicView") ?? true)
    }

    public func toJSON() -> JSONValue {
        .object(["edit": .strings(edit), "view": .strings(view), "publicView": .bool(publicView)])
    }
}

public struct Piece: Equatable, Sendable {

    /// The empty section-categorisation tree, matching `initSecCategorization()`.
    public static func initSecCategorization() -> JSONValue {
        .object([
            "Pre-Chiz Alap": .object(["Pre-Chiz Alap": false]),
            "Alap": .object(["Alap": false, "Jor": false, "Alap-Jhala": false]),
            "Composition Type": .object([
                "Dhrupad": false, "Bandish": false, "Thumri": false, "Ghazal": false,
                "Qawwali": false, "Dhun": false, "Tappa": false, "Bhajan": false,
                "Kirtan": false, "Kriti": false, "Masitkhani Gat": false,
                "Razakhani Gat": false, "Ferozkhani Gat": false,
            ]),
            "Comp.-section/Tempo": .object([
                "Ati Vilambit": false, "Vilambit": false, "Madhya": false, "Drut": false,
                "Ati Drut": false, "Jhala": false,
            ]),
            "Tala": .object(["Ektal": false, "Tintal": false, "Rupak": false]),
            "Improvisation": .object(["Improvisation": false]),
            "Other": .object(["Other": false]),
            "Top Level": .string("None"),
        ])
    }

    // MARK: - Stored

    public var raga: Raga
    public var phraseGrid: [[Phrase]]
    public var durArrayGrid: [[Double]]
    public var sectionCatGrid: [[JSONValue]]
    public var adHocSectionCatGrid: [[[String]]]
    public var instrumentation: [Instrument] {
        // Re-pin the labels: a track whose instrument changed is written with its new label.
        didSet { storedInstrumentationLabels = instrumentationLabels }
    }
    public var trackTitles: [String]
    public var meters: [Meter]
    public var durTot: Double?
    public var title: String
    public var dateCreated: Date
    public var dateModified: Date
    public var location: String
    public var id: String?
    public var audioID: String?
    public var audioDBID: String?
    public var userID: String?
    public var name: String?
    public var familyName: String?
    public var givenName: String?
    public var permissions: String?
    public var explicitPermissions: ExplicitPermissions
    public var soloist: String?
    public var soloInstrument: String?
    /// The raw `excerptRange` document field, kept verbatim for round-tripping. Read and write
    /// it through `excerptRange`.
    public var excerptRangeJSON: JSONValue?
    public var assemblageDescriptors: [JSONValue]
    /// PROP-7: the transcription system, kept as stored (nil = absent = Hindustani). Its
    /// presence is the syllable tier's feature flag (`syllableTierEnabled`).
    public var system: TranscriptionSystem?
    /// PROP-7 `lyricsText`: per-track source text as given, for reference only and never
    /// parsed. The raw value, kept verbatim; read it through `lyricsText`.
    public var lyricsTextJSON: JSONValue?
    /// What the loader found in the syllable tier before it changed anything (invariants and
    /// the write guard on the document as it arrived). Empty for a piece built in memory.
    /// About the load, not the document, so two equal documents compare equal whatever
    /// their load reports say.
    @NotCompared public var loadReport = SyllableLoadReport()
    /// Per track, the syllable that covered each row-0 trajectory (by uniqueId) when the tier
    /// was last settled. The repair after an edit continues from it on packs whose legacy
    /// fields are empty by design (everything but hindi-urdu). Bookkeeping, not content.
    @NotCompared var syllableCoverage: [[String: Syllable]] = []
    /// The `instrumentation` labels as stored. A label this build has no `Instrument` for is
    /// modelled as a sitar (as before) but written back as it came, never as "Sitar".
    var storedInstrumentationLabels: [String] = []
    /// `phraseGrid` tracks beyond the instrumentation list (a track with no label), kept as
    /// stored and written back after the modelled ones. They used to be dropped on load.
    /// Not modelled, drawn or played; never healed or projected (contract: no label = not vocal).
    public var unmodelledTracks: [JSONValue] = []
    /// The matching `durArrayGrid` rows, kept the same way.
    var unmodelledDurArrays: [JSONValue] = []
    public var extra: [String: JSONValue]

    // MARK: - Init

    public init(phrases: [Phrase] = [],
                durTot: Double? = nil,
                durArray: [Double]? = nil,
                raga: Raga = Raga(),
                title: String = "untitled",
                dateCreated: Date = Date(),
                dateModified: Date = Date(),
                location: String = "Santa Cruz",
                id: String? = nil,
                audioID: String? = nil,
                audioDBID: String? = nil,
                userID: String? = nil,
                name: String? = nil,
                familyName: String? = nil,
                givenName: String? = nil,
                permissions: String? = nil,
                sectionStarts: [Int]? = nil,
                instrumentation: [Instrument] = [.sitar],
                trackTitles: [String]? = nil,
                meters: [Meter] = [],
                sectionCategorization: [JSONValue]? = nil,
                explicitPermissions: ExplicitPermissions? = nil,
                soloist: String? = nil,
                soloInstrument: String? = nil,
                phraseGrid: [[Phrase]]? = nil,
                durArrayGrid: [[Double]]? = nil,
                sectionStartsGrid: [[Int]]? = nil,
                sectionCatGrid: [[JSONValue]]? = nil,
                excerptRangeJSON: JSONValue? = nil,
                adHocSectionCatGrid: [[[String]]]? = nil,
                assemblageDescriptors: [JSONValue]? = nil,
                extra: [String: JSONValue] = [:]) {
        self.meters = meters
        self.raga = raga
        self.title = title
        self.dateCreated = WireDate.milliseconds(dateCreated)
        self.dateModified = WireDate.milliseconds(dateModified)
        self.location = location
        self.id = id
        self.audioID = audioID
        self.audioDBID = audioDBID
        self.userID = userID
        self.name = name
        self.familyName = familyName
        self.givenName = givenName
        self.permissions = permissions
        self.soloist = soloist
        self.soloInstrument = soloInstrument
        self.instrumentation = instrumentation
        self.storedInstrumentationLabels = instrumentation.map(\.rawValue)
        self.excerptRangeJSON = excerptRangeJSON
        self.assemblageDescriptors = assemblageDescriptors ?? []
        self.explicitPermissions = explicitPermissions ?? ExplicitPermissions()
        self.extra = extra
        self.durTot = nil

        var titles = trackTitles ?? Array(repeating: "", count: instrumentation.count)
        while titles.count < instrumentation.count { titles.append("") }
        while titles.count > instrumentation.count { titles.removeLast() }
        self.trackTitles = titles

        self.sectionCatGrid = []
        self.adHocSectionCatGrid = []

        let trackCount = Swift.max(instrumentation.count, 1)
        var grid = phraseGrid ?? [phrases]
        while grid.count < trackCount { grid.append([]) }
        if grid.count > trackCount { grid.removeSubrange(trackCount...) }
        self.phraseGrid = grid

        var durGrid = durArrayGrid ?? [durArray ?? []]
        while durGrid.count < trackCount { durGrid.append([]) }
        if durGrid.count > trackCount { durGrid.removeSubrange(trackCount...) }
        self.durArrayGrid = durGrid

        // Section starts live on the phrases now; the grid forms are migrations.
        if let sectionStartsGrid {
            setSectionStartsGrid(sectionStartsGrid)
        } else if let sectionStarts {
            setSectionStartsGrid([sectionStarts])
        } else {
            for t in self.phraseGrid.indices where !self.phraseGrid[t].isEmpty {
                self.phraseGrid[t][0].isSectionStart = true
            }
        }

        let starts = sectionStartsGridComputed
        if var given = sectionCatGrid {
            if given.isEmpty { given.append(starts[0].map { _ in Piece.initSecCategorization() }) }
            // NOTE: piece.ts appends a row per extra instrument even when a full grid was given,
            // so a two-track piece comes back with three rows. Preserved deliberately: dropping
            // it would change what a re-save writes.
            for i in 1..<Swift.max(trackCount, 1) where i < starts.count {
                given.append(starts[i].map { _ in Piece.initSecCategorization() })
            }
            self.sectionCatGrid = given
        } else {
            self.sectionCatGrid = starts.enumerated().map { idx, ss in
                if idx == 0, let legacy = sectionCategorization {
                    return legacy.map(Piece.cleanUpSectionCategorization)
                }
                return ss.map { _ in Piece.initSecCategorization() }
            }
        }

        if let adHoc = adHocSectionCatGrid {
            self.adHocSectionCatGrid = adHoc.map { track in track.map { $0.filter { !$0.isEmpty } } }
        } else {
            self.adHocSectionCatGrid = self.sectionCatGrid.map { sc in sc.map { _ in [] } }
        }
        while self.adHocSectionCatGrid.count < starts.count {
            self.adHocSectionCatGrid.append((self.adHocSectionCatGrid.first ?? []).map { _ in [] })
        }

        if self.phraseGrid[0].isEmpty {
            self.durTot = durTot ?? 1
            self.durArrayGrid[0] = []
        } else {
            durTotFromPhrases()
            durArrayFromPhrases()
            updateStartTimes()
        }
        putRagaInPhrase()

        // A track that gained section starts since it was saved needs categorisations for them.
        for (idx, ss) in sectionStartsGridComputed.enumerated() where idx < self.sectionCatGrid.count {
            let deficit = ss.count - self.sectionCatGrid[idx].count
            if deficit > 0 {
                self.sectionCatGrid[idx].append(contentsOf: (0..<deficit).map { _ in Piece.initSecCategorization() })
            }
        }

        ensureStringSynchronization()
    }

    // MARK: - Excerpt

    /// When set, the transcription covers only `[start, end]` seconds of the audio recording,
    /// and every time in this piece (phrases, meters, the Score, the DisplayDescription) is
    /// relative to `start`. The web app slices the decoded audio to this range before playing it,
    /// offsets the melograph chunk starts by `-start`, shows `time + start` on the axis in
    /// "real time" mode, and takes `end - start` as the timeline duration
    /// (EditorComponent.vue:943, EditorAudioPlayer.vue:1936, MelographLayer.vue:109, XAxis.vue:113).
    /// Written as `{"start": s, "end": e}`; `null` or a malformed object reads as nil (and is
    /// re-emitted as it came); setting nil drops the key, as the web's `undefined` does.
    public var excerptRange: (start: Double, end: Double)? {
        get {
            guard let obj = excerptRangeJSON, let start = obj.double("start"),
                  let end = obj.double("end") else { return nil }
            return (start, end)
        }
        set {
            excerptRangeJSON = newValue.map { .object(["start": .number($0.start), "end": .number($0.end)]) }
        }
    }

    /// `lyricsText[track]`: a string, or nil for null / absent.
    public var lyricsText: [String?]? {
        get { lyricsTextJSON?.arrayValue.map { $0.map(\.stringValue) } }
        set { lyricsTextJSON = newValue.map { .array($0.map { $0.map(JSONValue.string) ?? .null }) } }
    }

    /// The instrumentation as written to the wire: each track's stored label while it still
    /// names the modelled instrument, else the instrument's own label.
    public var instrumentationLabels: [String] {
        instrumentation.enumerated().map { i, inst in
            if i < storedInstrumentationLabels.count {
                let label = storedInstrumentationLabels[i]
                if (Instrument(rawValue: label) ?? .sitar) == inst { return label }
            }
            return inst.rawValue
        }
    }

    // MARK: - Track-0 shorthands

    public var phrases: [Phrase] {
        get { phraseGrid.first ?? [] }
        set { if phraseGrid.isEmpty { phraseGrid = [newValue] } else { phraseGrid[0] = newValue } }
    }

    public var durArray: [Double] { durArrayGrid.first ?? [] }
    public var sectionCategorization: [JSONValue] { sectionCatGrid.first ?? [] }

    /// Derived from `phrase.isSectionStart`, which is where the truth lives now.
    public var sectionStartsGridComputed: [[Int]] {
        phraseGrid.map { phrases in
            phrases.enumerated().filter { $0.element.isSectionStart == true }.map(\.offset)
        }
    }

    public var sectionStarts: [Int] { sectionStartsGridComputed.first ?? [] }

    private mutating func setSectionStartsGrid(_ grid: [[Int]]) {
        for (trackIdx, indices) in grid.enumerated() where trackIdx < phraseGrid.count {
            for pIdx in phraseGrid[trackIdx].indices {
                phraseGrid[trackIdx][pIdx].isSectionStart = indices.contains(pIdx)
            }
        }
    }

    // MARK: - Timing

    /// Tracks are padded with silence to the longest one so every track spans the same timeline.
    public mutating func durTotFromPhrases() {
        let durTots = phraseGrid.map { $0.reduce(0.0) { $0 + ($1.durTot ?? 0) } }
        let maxDurTot = durTots.max() ?? 0
        durTot = maxDurTot
        for (t, d) in durTots.enumerated() where d != maxDurTot {
            let extra = maxDurTot - d
            let silent = Trajectory(id: 12, pitches: [], durTot: extra, fundID12: raga.fundamental)
            if phraseGrid[t].isEmpty {
                var p = Phrase(trajectories: [silent], durTot: extra, raga: raga,
                               instrumentation: instrumentation.map(\.rawValue))
                p.reset()
                phraseGrid[t] = [p]
            } else {
                let last = phraseGrid[t].count - 1
                phraseGrid[t][last].trajectories.append(silent)
                phraseGrid[t][last].reset()
            }
        }
    }

    public mutating func durArrayFromPhrases() {
        durTotFromPhrases()
        // Heal a phrase whose durTot came back NaN by dropping the offending trajectories
        // (piece.ts:706-725). piece.ts leaves the piece's own durTot NaN afterwards; a healed
        // piece should not carry NaN, so the total is recomputed once the phrases are clean.
        var healed = false
        for idx in phraseGrid.indices {
            for pIdx in phraseGrid[idx].indices where (phraseGrid[idx][pIdx].durTot ?? 0).isNaN {
                phraseGrid[idx][pIdx].trajectories.removeAll { $0.durTot.isNaN }
                phraseGrid[idx][pIdx].reset()
                healed = true
            }
        }
        if healed { durTotFromPhrases() }
        guard let total = durTot, total > 0 else { return }
        for idx in phraseGrid.indices {
            durArrayGrid[idx] = phraseGrid[idx].map { ($0.durTot ?? 0) / total }
            updateStartTimes()
        }
    }

    public func durStarts(track: Int = 0) -> [Double] {
        guard let total = durTot, durArrayGrid.indices.contains(track) else { return [] }
        return getStarts(durArrayGrid[track].map { $0 * total })
    }

    public mutating func updateStartTimes() {
        for idx in phraseGrid.indices {
            let starts = durStarts(track: idx)
            for i in phraseGrid[idx].indices {
                phraseGrid[idx][i].startTime = i < starts.count ? starts[i] : nil
                phraseGrid[idx][i].pieceIdx = i
                phraseGrid[idx][i].assignPhraseIdx()
            }
        }
    }

    public mutating func putRagaInPhrase() {
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices { phraseGrid[t][p].raga = raga }
        }
    }

    public mutating func updateFundamental(_ fundamental: Double) {
        raga.fundamental = fundamental
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices { phraseGrid[t][p].updateFundamental(fundamental) }
        }
        putRagaInPhrase()
    }

    /// Sitar and Sarangi are polyphonic: every phrase must have a second string spanning exactly
    /// the phrase, silent when there is nothing on it. Idempotent — an existing silent trajectory
    /// keeps its uniqueId, so `toJSON → fromJSON → toJSON` is byte-stable (piece.ts:395-466).
    public mutating func ensureStringSynchronization() {
        let eps = 1e-6
        for trackIdx in phraseGrid.indices {
            guard instrumentation.indices.contains(trackIdx),
                  instrumentation[trackIdx].isPolyphonic else { continue }
            for pIdx in phraseGrid[trackIdx].indices {
                while phraseGrid[trackIdx][pIdx].trajectoryGrid.count < 2 {
                    phraseGrid[trackIdx][pIdx].trajectoryGrid.append([])
                }
                let second = phraseGrid[trackIdx][pIdx].trajectoryGrid[1]
                let hasNonSilentContent = second.contains { $0.id != 12 }

                if second.isEmpty || !hasNonSilentContent {
                    let target = phraseGrid[trackIdx][pIdx].durTot ?? 0
                    // DIVERGENCE (deliberate): piece.ts mints a fresh uniqueId for the silent
                    // string on every load. Keeping the existing id makes a re-save byte-stable.
                    if second.count == 1, abs(second[0].durTot - target) <= eps,
                       second[0].startTime == 0 {
                        continue
                    }
                    phraseGrid[trackIdx][pIdx].trajectoryGrid[1] = [
                        Trajectory(id: 12, pitches: [], durTot: target,
                                   fundID12: raga.fundamental, uniqueId: second.first?.uniqueId,
                                   startTime: 0)
                    ]
                    phraseGrid[trackIdx][pIdx].reset()
                    continue
                }

                // Reconcile a drifted second string against the phrase (the main string wins):
                // historic phrase divisions could leave string-2 trajectories spanning the
                // pre-division range, stretching the timeline against the audio.
                let target = phraseGrid[trackIdx][pIdx].durTot ?? 0
                var sum = second.reduce(0) { $0 + $1.durTot }
                if sum > target + eps {
                    var i = phraseGrid[trackIdx][pIdx].trajectoryGrid[1].count - 1
                    while i >= 0 {
                        let traj = phraseGrid[trackIdx][pIdx].trajectoryGrid[1][i]
                        if sum <= target + eps || traj.id != 12 { break }
                        let cut = Swift.min(sum - target, traj.durTot)
                        phraseGrid[trackIdx][pIdx].trajectoryGrid[1][i].durTot -= cut
                        sum -= cut
                        if phraseGrid[trackIdx][pIdx].trajectoryGrid[1][i].durTot < eps {
                            phraseGrid[trackIdx][pIdx].trajectoryGrid[1].remove(at: i)
                        }
                        i -= 1
                    }
                    phraseGrid[trackIdx][pIdx].reset()
                } else if sum < target - eps {
                    phraseGrid[trackIdx][pIdx].trajectoryGrid[1].append(
                        Trajectory(id: 12, pitches: [], durTot: target - sum,
                                   fundID12: raga.fundamental, startTime: sum))
                    phraseGrid[trackIdx][pIdx].reset()
                }
            }
        }
    }

    // MARK: - Queries

    public func allTrajectories(track: Int = 0, stringIdx: Int = 0) -> [Trajectory] {
        guard phraseGrid.indices.contains(track) else { return [] }
        return phraseGrid[track].flatMap { phrase -> [Trajectory] in
            phrase.trajectoryGrid.indices.contains(stringIdx) ? phrase.trajectoryGrid[stringIdx] : []
        }
    }

    public func allPitches(track: Int = 0, repetition: Bool = true) -> [Pitch] {
        var out: [Pitch] = []
        guard phraseGrid.indices.contains(track) else { return out }
        for p in phraseGrid[track] { out.append(contentsOf: p.allPitches()) }
        guard !repetition else { return out }
        return out.enumerated().filter { i, p in
            i == 0 || !(p.swara == out[i - 1].swara && p.oct == out[i - 1].oct && p.raised == out[i - 1].raised)
        }.map(\.element)
    }

    /// Drone frequencies come from the raga, not from the Chikari objects (PROP-3/SEM-2).
    public var chikariFreqs: [Double] { raga.chikariPitches.map { $0?.frequency ?? 0 } }

    public var groupsByTrack: [[Group]] {
        phraseGrid.map { phrases in phrases.flatMap { $0.groupsGrid.flatMap { $0 } } }
    }

    // MARK: - Legacy categorisation healing

    static func cleanUpSectionCategorization(_ value: JSONValue) -> JSONValue {
        guard var c = value.objectValue else { return value }
        if c["Improvisation"] == nil { c["Improvisation"] = .object(["Improvisation": false]) }
        if c["Other"] == nil { c["Other"] = .object(["Other": false]) }
        // The key was renamed; carry the old one across before deciding the top level.
        if c["Comp.-section/Tempo"] == nil, let old = c["Composition-section/Tempo"] {
            c["Comp.-section/Tempo"] = old
        }
        c.removeValue(forKey: "Composition-section/Tempo")

        if c["Top Level"] == nil {
            func someTrue(_ key: String) -> Bool {
                (c[key]?.objectValue ?? [:]).values.contains { $0.boolValue == true }
            }
            let top: String
            if c["Pre-Chiz Alap"]?["Pre-Chiz Alap"]?.boolValue == true {
                top = "Pre-Chiz Alap"
            } else if someTrue("Alap") {
                top = "Alap"
            } else if someTrue("Composition Type") || someTrue("Comp.-section/Tempo") || someTrue("Tala") {
                top = "Composition"
            } else if c["Improvisation"]?["Improvisation"]?.boolValue == true {
                top = "Improvisation"
            } else if c["Other"]?["Other"]?.boolValue == true {
                top = "Other"
            } else {
                top = "None"
            }
            c["Top Level"] = .string(top)
        }
        return .object(c)
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = [
        "raga", "durTot", "durArray", "title", "dateCreated", "dateModified", "location", "_id",
        "audioID", "audio_DB_ID", "userID", "permissions", "name", "family_name", "given_name",
        "sectionStarts", "instrumentation", "trackTitles", "meters", "sectionCategorization",
        "explicitPermissions", "soloist", "soloInstrument", "phraseGrid", "phrases",
        "durArrayGrid", "sectionStartsGrid", "sectionCatGrid", "excerptRange",
        "adHocSectionCatGrid", "assemblageDescriptors", "collections", "system", "lyricsText",
    ]

    /// Loads a transcription document, healing it forward. `ragaRules` is the `/getRaagRule`
    /// response for this piece's raga. Like the web's `healLegacyRuleSet` it is a legacy heal
    /// only: it fills in a rule set for a piece saved before `ruleSet` was serialized and never
    /// replaces a stored one. The DB rules for a name can change after a piece was saved
    /// (Yaman gained komal ma on 2025-10-02) and the piece's ratios are indexed against the
    /// rule set it was saved with (contract DIVERGENCES RAGA-4).
    public static func fromJSON(_ obj: JSONValue, ragaRules: JSONValue? = nil) -> Piece {
        var ragaJSON = obj["raga"]
        if let ragaRules, let existing = ragaJSON, !Raga.hasStoredRuleSet(existing) {
            ragaJSON = Raga.graftRuleSet(into: existing, rules: ragaRules)
        }
        let raga = ragaJSON.map(Raga.fromJSON) ?? Raga()
        let ratios = raga.stratifiedRatios
        let fundamental = raga.fundamental

        let instrumentationLabels = obj.strings("instrumentation") ?? ["Sitar"]
        let instrumentation = instrumentationLabels.map { Instrument(rawValue: $0) ?? .sitar }

        // Legacy single-track documents carry `phrases`, not `phraseGrid`.
        var rows = obj.array("phraseGrid")
        if rows == nil, let legacy = obj.array("phrases") {
            rows = [.array(legacy)]
            while rows!.count < instrumentation.count { rows!.append(.array([])) }
        }
        // Tracks beyond the instrumentation are not modelled; keep them as they came.
        // DIVERGENCE (deliberate): piece.ts truncates phraseGrid to instrumentation.length, so
        // those tracks are lost there; here they round-trip (strict on what is not understood).
        let modelledCount = Swift.max(instrumentation.count, 1)
        let unmodelled = Array((rows ?? []).dropFirst(modelledCount))
        let unmodelledDurs = Array((obj.array("durArrayGrid") ?? []).dropFirst(modelledCount))
        var phraseGrid = (rows ?? []).prefix(modelledCount).enumerated().map { trackIdx, row in
            let instrument = instrumentation.indices.contains(trackIdx) ? instrumentation[trackIdx] : nil
            return (row.arrayValue ?? []).map {
                Phrase.fromJSON($0, ratios: ratios, fundamental: fundamental, instrument: instrument)
            }
        }

        // Migration: an old sectionStartsGrid only fills in phrases that have no flag yet.
        if let grid = obj.array("sectionStartsGrid") {
            for (trackIdx, indices) in grid.enumerated() where trackIdx < phraseGrid.count {
                let set = Set((indices.arrayValue ?? []).compactMap(\.intValue))
                for pIdx in phraseGrid[trackIdx].indices where phraseGrid[trackIdx][pIdx].isSectionStart == nil {
                    phraseGrid[trackIdx][pIdx].isSectionStart = set.contains(pIdx)
                }
            }
        }

        var piece = Piece(
            durTot: obj.double("durTot"),
            durArray: obj.doubles("durArray"),
            raga: raga,
            title: obj.string("title") ?? "untitled",
            dateCreated: WireDate.parse(obj["dateCreated"]) ?? Date(),
            dateModified: WireDate.parse(obj["dateModified"]) ?? Date(),
            location: obj.string("location") ?? "Santa Cruz",
            id: WireObjectID.parse(obj["_id"]),
            audioID: obj.string("audioID"),
            audioDBID: obj.string("audio_DB_ID"),
            userID: obj.string("userID"),
            name: obj.string("name"),
            familyName: obj.string("family_name"),
            givenName: obj.string("given_name"),
            permissions: obj.string("permissions"),
            sectionStarts: obj.array("sectionStarts")?.compactMap(\.intValue),
            instrumentation: instrumentation,
            trackTitles: obj.strings("trackTitles"),
            meters: (obj.array("meters") ?? []).map(Meter.fromJSON),
            sectionCategorization: obj.array("sectionCategorization"),
            explicitPermissions: obj["explicitPermissions"].map(ExplicitPermissions.fromJSON),
            soloist: obj.string("soloist"),
            soloInstrument: obj.string("soloInstrument"),
            phraseGrid: phraseGrid,
            durArrayGrid: obj.array("durArrayGrid")?.map { ($0.arrayValue ?? []).compactMap(\.doubleValue) },
            sectionStartsGrid: nil,  // already applied to the phrases above
            sectionCatGrid: obj.array("sectionCatGrid")?.map { $0.arrayValue ?? [] },
            excerptRangeJSON: obj.objectValue?["excerptRange"],  // a wire null stays a null
            adHocSectionCatGrid: obj.array("adHocSectionCatGrid")?.map { track in
                (track.arrayValue ?? []).map { ($0.arrayValue ?? []).compactMap(\.stringValue) }
            },
            assemblageDescriptors: obj.array("assemblageDescriptors"),
            extra: obj.extras(excluding: knownKeys)
        )

        piece.reconnectGroups()
        piece.healSlideAtStart()
        for t in piece.phraseGrid.indices {
            for p in piece.phraseGrid[t].indices { piece.phraseGrid[t][p].consolidateSilentTrajs() }
        }
        piece.durArrayFromPhrases()
        piece.ensureStringSynchronization()

        piece.storedInstrumentationLabels = instrumentationLabels
        piece.unmodelledTracks = unmodelled
        piece.unmodelledDurArrays = unmodelledDurs
        piece.system = obj.objectValue?["system"].map(TranscriptionSystem.init(json:))
        piece.lyricsTextJSON = obj.objectValue?["lyricsText"]
        piece.loadSyllableTier(rawPhraseGrid: rows ?? [])
        return piece
    }

    /// PROP-8 on load: report the tier as it arrived (invariants, write guard), persist the
    /// heal when the flag is on, then make every phrase that carries the tier hold its
    /// projection in memory, so what is drawn and played is what a save will write.
    private mutating func loadSyllableTier(rawPhraseGrid: [JSONValue]) {
        var report = SyllableLoadReport()
        // The model gives every trajectory a uniqueId on load, so a missing one is only
        // visible in the document itself.
        for (k, track) in rawPhraseGrid.enumerated() {
            for (p, ph) in (track.arrayValue ?? []).enumerated() {
                // the reference skips a phrase whose `syllables` is malformed (not a list)
                if let raw = ph.objectValue?["syllables"], !raw.isNull, raw.arrayValue == nil { continue }
                let row0 = ph["trajectoryGrid"]?.arrayValue?.first?.arrayValue ?? ph["trajectories"]?.arrayValue ?? []
                for (i, t) in row0.enumerated() where (t["uniqueId"]?.stringValue ?? "").isEmpty {
                    report.errors.append(SyllableViolation(code: "traj-uid-missing", location: "track \(k) phrase \(p) traj \(i)"))
                }
            }
        }
        let found = checkSyllableInvariants()
        report.errors = (report.errors + found.errors).sorted()
        report.warnings = found.warnings
        (report.legacySafe, report.legacySafeReasons) = legacySafe()
        loadReport = report
        if syllableTierEnabled { persistHealedSyllables() }
        applySyllableProjection()
        recordSyllableCoverage()
    }

    /// A group's serialized members are stale copies; the live trajectories are the ones at the
    /// same `num` on the phrase's main string.
    private mutating func reconnectGroups() {
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices {
                let main = phraseGrid[t][p].trajectoryGrid[0]
                for g in phraseGrid[t][p].groupsGrid.indices {
                    for gi in phraseGrid[t][p].groupsGrid[g].indices {
                        let nums = phraseGrid[t][p].groupsGrid[g][gi].trajectoryNums
                        phraseGrid[t][p].groupsGrid[g][gi].trajectoryUniqueIds = nums.compactMap {
                            main.indices.contains($0) ? main[$0].uniqueId : nil
                        }
                        // Membership is recorded on the trajectory too, as the Group constructor does.
                        let groupId = phraseGrid[t][p].groupsGrid[g][gi].id
                        for n in nums where phraseGrid[t][p].trajectoryGrid[0].indices.contains(n) {
                            phraseGrid[t][p].trajectoryGrid[0][n].groupId = groupId
                        }
                    }
                }
            }
        }
    }

    /// A slide cannot be the first thing that happens on a string — there is nothing to slide
    /// from. Historic data has them; they are plucks.
    private mutating func healSlideAtStart() {
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices {
                for s in Swift.min(2, phraseGrid[t][p].trajectoryGrid.count) == 0 ? 0..<0 : 0..<Swift.min(2, phraseGrid[t][p].trajectoryGrid.count) {
                    for i in phraseGrid[t][p].trajectoryGrid[s].indices {
                        let arts = phraseGrid[t][p].trajectoryGrid[s][i].articulations
                        let atZero = arts["0"]?.name == "slide" || arts["0.00"]?.name == "slide"
                        if atZero, arts["0.00"] != nil {
                            phraseGrid[t][p].trajectoryGrid[s][i].articulations["0.00"]?.name = "pluck"
                        }
                    }
                }
            }
        }
    }

    /// `durArray`, `sectionCategorization`, `sectionStarts`, `sectionStartsGrid`, `phrases` and
    /// `collections` are all stripped: duplicates of the grid forms, or server-managed metadata
    /// the model must not clobber (PIECE-2 / PROP-2).
    public func toJSON() -> JSONValue {
        // Dual-write (PROP-8): the legacy fields of every phrase that carries the syllable
        // tier are written as its projection. Settled edits keep the model projected already;
        // projecting a copy here makes that hold for a save whatever touched the fields.
        var piece = self
        piece.applySyllableProjection()
        return piece.wireJSON()
    }

    private func wireJSON() -> JSONValue {
        jsonObject([
            ("raga", raga.toJSON()),
            ("durTot", .optional(durTot)),
            ("title", .string(title)),
            ("dateCreated", WireDate.json(dateCreated)),
            ("dateModified", WireDate.json(dateModified)),
            ("location", .string(location)),
            ("_id", .optional(id)),
            ("audioID", .optional(audioID)),
            ("userID", .optional(userID)),
            ("permissions", .optional(permissions)),
            ("name", .optional(name)),
            ("family_name", .optional(familyName)),
            ("given_name", .optional(givenName)),
            ("instrumentation", .strings(instrumentationLabels)),
            ("trackTitles", .strings(trackTitles)),
            ("meters", .array(meters.map { $0.toJSON() })),
            ("explicitPermissions", explicitPermissions.toJSON()),
            ("soloist", .optional(soloist)),
            ("soloInstrument", .optional(soloInstrument)),
            ("phraseGrid", .array(phraseGrid.map { row in .array(row.map { $0.toJSON() }) } + unmodelledTracks)),
            ("durArrayGrid", .array(durArrayGrid.map { JSONValue.numbers($0) } + unmodelledDurArrays)),
            ("sectionCatGrid", .array(sectionCatGrid.map { JSONValue.array($0) })),
            ("excerptRange", excerptRangeJSON),
            ("adHocSectionCatGrid", .array(adHocSectionCatGrid.map { track in
                .array(track.map { JSONValue.strings($0) })
            })),
            ("assemblageDescriptors", .array(assemblageDescriptors)),
            ("system", system?.json),
            ("lyricsText", lyricsTextJSON),
        ], extra: extra)
    }
}

/// A stored property that equality ignores (metadata about how a value was made).
@propertyWrapper
public struct NotCompared<Value: Sendable>: Equatable, Sendable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public static func == (_: Self, _: Self) -> Bool { true }
}
