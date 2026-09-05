// Meter — the tala grid: a hierarchy of nested PulseStructures whose leaves are the pulses the
// metronome clicks and the canvas rules. Ported from `src/js/meter.ts`.
//
// M1 scope (see docs/briefs/core.md): construction from a hierarchy or a tala preset, decoding
// that preserves everything on the wire, the read-only queries the player and canvas need, and a
// round-tripping toJSON. The growth/offset/tempo EDITING operations (growCycle, addTimePoints,
// offsetPulse, trimEndTime…) are M4 and are deliberately not ported.

import Foundation

/// One level of the hierarchy: either an even subdivision count, or a segmented one
/// (Tintal's `[4, 4, 4, 4]`, Jhoomra's `[3, 4, 3, 4]`).
public enum HierarchyLevel: Equatable, Sendable {
    case count(Int)
    case segments([Int])

    public var total: Int {
        switch self {
        case .count(let n): return n
        case .segments(let s): return s.reduce(0, +)
        }
    }

    public var segmentsOrNil: [Int]? {
        if case .segments(let s) = self { return s }
        return nil
    }

    public var json: JSONValue {
        switch self {
        case .count(let n): return .number(Double(n))
        case .segments(let s): return .array(s.map { .number(Double($0)) })
        }
    }

    public static func from(_ v: JSONValue) -> HierarchyLevel {
        if let a = v.arrayValue { return .segments(a.map { $0.intValue ?? 0 }) }
        return .count(v.intValue ?? 0)
    }
}

/// A vibhaga marker: "X" (sam), "O" (khali) or a beat number.
public enum VibhagaBeat: Equatable, Sendable {
    case marker(String)
    case number(Int)

    public var json: JSONValue {
        switch self {
        case .marker(let s): return .string(s)
        case .number(let n): return .number(Double(n))
        }
    }

    public static func from(_ v: JSONValue) -> VibhagaBeat {
        if let s = v.stringValue { return .marker(s) }
        return .number(v.intValue ?? 0)
    }
}

public struct TalaDefinition: Equatable, Sendable {
    public let hierarchy: [HierarchyLevel]
    public let vibhaga: [VibhagaBeat]
}

public struct Affiliation: Equatable, Sendable {
    public var psId: String
    public var idx: Int
    public var layer: Int?
    public var segmentedMeterIdx: Int
    public var strong: Bool

    public init(psId: String, idx: Int, layer: Int? = nil, segmentedMeterIdx: Int = 0, strong: Bool = false) {
        self.psId = psId
        self.idx = idx
        self.layer = layer
        self.segmentedMeterIdx = segmentedMeterIdx
        self.strong = strong
    }

    public static func fromJSON(_ obj: JSONValue) -> Affiliation {
        Affiliation(psId: obj.string("psId") ?? "",
                    idx: obj.int("idx") ?? 0,
                    layer: obj.int("layer"),
                    segmentedMeterIdx: obj.int("segmentedMeterIdx") ?? 0,
                    strong: obj.bool("strong") ?? false)
    }

    public func toJSON() -> JSONValue {
        jsonObject([
            ("psId", .string(psId)),
            ("idx", .number(Double(idx))),
            ("layer", .optional(layer)),
            ("segmentedMeterIdx", .number(Double(segmentedMeterIdx))),
            ("strong", .bool(strong)),
        ])
    }
}

public struct Pulse: Equatable, Sendable {
    public var realTime: Double
    public var uniqueId: String
    public var affiliations: [Affiliation]
    public var meterId: String?
    /// False means a placeholder outside the meter's corporeal range — present in the grid but
    /// not drawn or clicked.
    public var corporeal: Bool

    public init(realTime: Double = 0,
                uniqueId: String? = nil,
                affiliations: [Affiliation] = [],
                meterId: String? = nil,
                corporeal: Bool = true) {
        self.realTime = realTime
        self.uniqueId = uniqueId ?? UUID().uuidString
        self.affiliations = affiliations
        self.meterId = meterId
        self.corporeal = corporeal
    }

    /// The finest layer this pulse belongs to; 0 is the matra level.
    public var lowestLayer: Int? { affiliations.compactMap(\.layer).min() }

    public static func fromJSON(_ obj: JSONValue) -> Pulse {
        Pulse(realTime: obj.double("realTime") ?? 0,
              uniqueId: obj.string("uniqueId"),
              affiliations: (obj.array("affiliations") ?? []).map(Affiliation.fromJSON),
              meterId: obj.string("meterId"),
              corporeal: obj.bool("corporeal") ?? true)
    }

    public func toJSON() -> JSONValue {
        jsonObject([
            ("realTime", .number(realTime)),
            ("uniqueId", .string(uniqueId)),
            ("affiliations", .array(affiliations.map { $0.toJSON() })),
            ("meterId", .optional(meterId)),
            ("corporeal", .bool(corporeal)),
        ])
    }
}

public struct PulseStructure: Equatable, Sendable {
    public var pulses: [Pulse]
    public var tempo: Double
    public var pulseDur: Double
    public var size: Int
    public var linearOffsets: [Double]
    public var proportionalOffsets: [Double]
    public var startTime: Double
    public var uniqueId: String
    public var frontWeighted: Bool
    public var layer: Int?
    public var parentPulseID: String?
    public var primary: Bool
    public var segmentedMeterIdx: Int
    public var meterId: String?

    /// Even structure: `size` pulses at `60 / tempo` apart from `startTime`.
    public init(tempo: Double = 60,
                size: Int = 4,
                startTime: Double = 0,
                uniqueId: String? = nil,
                frontWeighted: Bool = true,
                initPulse: Pulse? = nil,
                layer: Int? = nil,
                parentPulseID: String? = nil,
                primary: Bool = true,
                segmentedMeterIdx: Int = 0,
                meterId: String? = nil,
                proportionalOffsets: [Double]? = nil) {
        self.tempo = tempo
        self.pulseDur = 60 / tempo
        self.size = size
        self.startTime = startTime
        self.uniqueId = uniqueId ?? UUID().uuidString
        self.frontWeighted = frontWeighted
        self.layer = layer
        self.parentPulseID = parentPulseID
        self.primary = primary
        self.segmentedMeterIdx = segmentedMeterIdx
        self.meterId = meterId

        let dur = 60 / tempo
        let offsets = proportionalOffsets ?? Array(repeating: 0, count: Swift.max(size, 0))
        self.proportionalOffsets = offsets
        self.linearOffsets = offsets.map { $0 * dur }
        let psId = self.uniqueId
        var built: [Pulse] = []
        built.reserveCapacity(Swift.max(size, 0))
        for i in 0..<Swift.max(size, 0) {
            built.append(Pulse(
                realTime: startTime + (i < offsets.count ? offsets[i] * dur : 0) + Double(i) * dur,
                affiliations: [Affiliation(psId: psId,
                                           idx: i,
                                           layer: layer,
                                           segmentedMeterIdx: segmentedMeterIdx,
                                           strong: frontWeighted ? i == 0 : i == size - 1)],
                meterId: meterId))
        }
        if let initPulse, !built.isEmpty {
            built[frontWeighted ? 0 : built.count - 1] = initPulse
        }
        self.pulses = built
    }

    /// Load path: the wire carries the pulses themselves, so nothing is regenerated.
    public init(loading obj: JSONValue) {
        let tempo = obj.double("tempo") ?? 60
        self.tempo = tempo
        self.pulseDur = 60 / tempo
        self.size = obj.int("size") ?? 0
        self.startTime = obj.double("startTime") ?? 0
        self.uniqueId = obj.string("uniqueId") ?? UUID().uuidString
        self.frontWeighted = obj.bool("frontWeighted") ?? true
        self.layer = obj.int("layer")
        self.parentPulseID = obj.string("parentPulseID")
        self.primary = obj.bool("primary") ?? true
        self.segmentedMeterIdx = obj.int("segmentedMeterIdx") ?? 0
        self.meterId = obj.string("meterId")
        self.pulses = (obj.array("pulses") ?? []).map(Pulse.fromJSON)
        // METER-1: `offsets` on the wire are the PROPORTIONAL offsets.
        let offsets = obj.doubles("offsets") ?? Array(repeating: 0, count: pulses.count)
        self.proportionalOffsets = offsets
        self.linearOffsets = offsets.map { $0 * (60 / tempo) }
    }

    public var durTot: Double { Double(size) * pulseDur }

    /// Evenly divides one parent pulse into `size` children, the first (or last) of which IS the
    /// parent pulse — that shared pulse is what makes `lowestLayer` work.
    public static func fromPulse(_ pulse: Pulse, duration: Double, size: Int,
                                 frontWeighted: Bool = true, layer: Int = 0) -> (PulseStructure, Affiliation) {
        let ps = PulseStructure(tempo: 60 * Double(size) / duration,
                                size: size,
                                startTime: pulse.realTime,
                                frontWeighted: frontWeighted,
                                initPulse: pulse,
                                layer: layer,
                                parentPulseID: pulse.uniqueId,
                                meterId: pulse.meterId)
        let idx = frontWeighted ? 0 : ps.pulses.count - 1
        let affiliation = Affiliation(psId: ps.uniqueId, idx: idx, layer: layer,
                                      segmentedMeterIdx: 0, strong: true)
        return (ps, affiliation)
    }

    public func toJSON() -> JSONValue {
        jsonObject([
            ("pulses", .array(pulses.map { $0.toJSON() })),
            ("tempo", .number(tempo)),
            ("pulseDur", .number(pulseDur)),
            ("size", .number(Double(size))),
            ("startTime", .number(startTime)),
            ("uniqueId", .string(uniqueId)),
            ("frontWeighted", .bool(frontWeighted)),
            ("layer", .optional(layer)),
            ("parentPulseID", .optional(parentPulseID)),
            ("primary", .bool(primary)),
            ("segmentedMeterIdx", .number(Double(segmentedMeterIdx))),
            ("meterId", .optional(meterId)),
            ("offsets", .numbers(proportionalOffsets)),
        ])
    }
}

public struct Meter: Equatable, Sendable {

    public static let talaPresets: [String: TalaDefinition] = [
        "Tintal": .init(hierarchy: [.segments([4, 4, 4, 4]), .count(4)],
                        vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Tilwada": .init(hierarchy: [.segments([4, 4, 4, 4]), .count(4)],
                         vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Jhoomra": .init(hierarchy: [.segments([3, 4, 3, 4]), .count(4)],
                         vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Ada Chautal": .init(hierarchy: [.segments([2, 2, 2, 2, 2, 2, 2]), .count(4)],
                             vibhaga: [.marker("X"), .marker("O"), .number(2), .marker("O"),
                                       .number(3), .number(4), .marker("O")]),
        "Dhamar": .init(hierarchy: [.segments([5, 2, 3, 4]), .count(4)],
                        vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Deepchandi (Thumri)": .init(hierarchy: [.segments([3, 4, 3, 4]), .count(4)],
                                     vibhaga: [.marker("X"), .marker("O"), .number(2), .number(3)]),
        "Deepchandi (Dhrupad)": .init(hierarchy: [.segments([4, 2, 4, 2]), .count(4)],
                                      vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Ektal": .init(hierarchy: [.segments([2, 2, 2, 2, 2, 2]), .count(4)],
                       vibhaga: [.marker("X"), .marker("O"), .number(2), .marker("O"),
                                 .number(3), .number(4)]),
        "Jhaptal": .init(hierarchy: [.segments([2, 3, 2, 3]), .count(4)],
                         vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3)]),
        "Sool Taal": .init(hierarchy: [.segments([2, 2, 2, 2, 2]), .count(4)],
                           vibhaga: [.marker("X"), .number(2), .marker("O"), .number(3), .number(4)]),
        "Keherwa": .init(hierarchy: [.count(4), .count(4)],
                         vibhaga: [.marker("X"), .marker("O")]),
        "Rupak": .init(hierarchy: [.count(3), .count(2), .count(2)],
                       vibhaga: [.marker("X"), .number(2), .number(3)]),
        "Tivra": .init(hierarchy: [.segments([3, 2, 2]), .count(4)],
                       vibhaga: [.marker("X"), .number(2), .number(3)]),
        "Dadra": .init(hierarchy: [.segments([3, 3]), .count(4)],
                       vibhaga: [.marker("X"), .marker("O")]),
    ]

    public var hierarchy: [HierarchyLevel]
    public var pulseStructures: [[PulseStructure]]
    public var startTime: Double
    public var uniqueId: String
    public var repetitions: Int
    public var tempo: Double
    public var relCorpLims: [Double]
    public var propCorpLims: [Double]
    public var talaName: String?
    public var vibhaga: [VibhagaBeat]
    public var extra: [String: JSONValue]

    public init(hierarchy: [HierarchyLevel] = [.count(4), .count(4)],
                startTime: Double = 0,
                tempo: Double = 60,
                uniqueId: String? = nil,
                repetitions: Int = 1,
                relCorpLims: [Double]? = nil,
                propCorpLims: [Double]? = nil,
                pulseStructures: [[PulseStructure]]? = nil,
                talaName: String? = nil,
                vibhaga: [VibhagaBeat]? = nil,
                extra: [String: JSONValue] = [:]) {
        self.uniqueId = uniqueId ?? UUID().uuidString
        self.repetitions = repetitions
        self.hierarchy = hierarchy
        self.startTime = startTime
        self.tempo = tempo
        self.talaName = talaName
        self.extra = extra
        self.pulseStructures = pulseStructures ?? []
        self.relCorpLims = []
        self.propCorpLims = []
        self.vibhaga = []

        if pulseStructures == nil { buildPulseStructures() }

        if let relCorpLims {
            self.relCorpLims = relCorpLims
            self.propCorpLims = durTot == 0 ? [0, 1] : relCorpLims.map { $0 / durTot }
        } else if let propCorpLims {
            self.propCorpLims = propCorpLims
            self.relCorpLims = propCorpLims.map { $0 * durTot }
        } else if pulseStructures != nil, let leaves = self.pulseStructures.last?.flatMap(\.pulses),
                  leaves.contains(where: { !$0.corporeal }),
                  let first = leaves.first(where: \.corporeal), let last = leaves.last(where: \.corporeal) {
            // DIVERGENCE (deliberate): the wire carries each pulse's `corporeal` flag but not the
            // limits, and meter.ts resets the range to the whole meter on load, so hidden pulses
            // reappear after a save. Take the range from the flags instead.
            self.relCorpLims = [first.realTime - startTime, last.realTime - startTime]
            self.propCorpLims = durTot == 0 ? [0, 1] : self.relCorpLims.map { $0 / durTot }
        } else {
            self.relCorpLims = [0, durTot]
            self.propCorpLims = [0, 1]
        }
        limitRelTemporalCorporeality(self.relCorpLims[0], self.relCorpLims[1])

        if let vibhaga {
            self.vibhaga = vibhaga
        } else {
            let numSegments = hierarchy.first.map { level -> Int in
                if case .segments(let s) = level { return s.count }
                return level.total
            } ?? 0
            self.vibhaga = [.marker("X")] + (0..<Swift.max(numSegments - 1, 0)).map { .number($0 + 2) }
        }
    }

    public static func fromTala(_ name: String, startTime: Double, tempo: Double,
                                repetitions: Int) -> Meter? {
        guard let preset = talaPresets[name] else { return nil }
        return Meter(hierarchy: preset.hierarchy, startTime: startTime, tempo: tempo,
                     repetitions: repetitions, talaName: name, vibhaga: preset.vibhaga)
    }

    // MARK: - Construction

    /// Builds the nested pulse structures from the hierarchy (meter.ts:474-640), one cycle at a
    /// time and concatenated per layer (which is also what `growCycle` appends).
    private mutating func buildPulseStructures() {
        pulseStructures = hierarchy.map { _ in [] }
        for rep in 0..<Swift.max(repetitions, 0) {
            let cycle = Meter.buildCycle(rep: rep, hierarchy: hierarchy, cycleDur: cycleDur,
                                         startTime: startTime, meterId: uniqueId)
            for i in cycle.indices { pulseStructures[i].append(contentsOf: cycle[i]) }
        }
    }

    /// One cycle's structures for every layer. Layer 0 lays the cycle out from
    /// `startTime + rep * cycleDur`; every deeper layer subdivides each pulse of the layer
    /// above, and the subdivision's first (or last, when back-weighted) pulse IS the parent
    /// pulse — in TS by object identity, here by copying the parent's affiliations down and
    /// mirroring the new affiliation back up, which is the same end state.
    static func buildCycle(rep: Int, hierarchy: [HierarchyLevel], cycleDur: Double,
                           startTime: Double, meterId: String) -> [[PulseStructure]] {
        var grid: [[PulseStructure]] = []
        func attach(_ ps: PulseStructure, affiliation: Affiliation,
                    parentAt: (layer: Int, ps: Int, pulse: Int)) -> PulseStructure {
            grid[parentAt.layer][parentAt.ps].pulses[parentAt.pulse].affiliations.append(affiliation)
            var child = ps
            let idx = child.frontWeighted ? 0 : child.pulses.count - 1
            if child.pulses.indices.contains(idx) {
                child.pulses[idx] = grid[parentAt.layer][parentAt.ps].pulses[parentAt.pulse]
            }
            return child
        }
        for (i, h) in hierarchy.enumerated() {
            var layerPSs: [PulseStructure] = []
            if i == 0 {
                switch h {
                case .count(let n):
                    layerPSs.append(PulseStructure(tempo: 60 * Double(n) / cycleDur, size: n,
                                                   startTime: Double(rep) * cycleDur + startTime,
                                                   layer: i, meterId: meterId))
                case .segments(let segs):
                    let summed = segs.reduce(0, +)
                    let tempo_ = 60 * Double(summed) / cycleDur
                    let beatDur = cycleDur / Double(summed)
                    for (j, subH) in segs.enumerated() {
                        let start = startTime + beatDur * Double(segs.prefix(j).reduce(0, +)) + Double(rep) * cycleDur
                        layerPSs.append(PulseStructure(tempo: tempo_, size: subH, startTime: start, layer: i,
                                                       primary: j == 0, segmentedMeterIdx: j, meterId: meterId))
                    }
                }
            } else {
                for psIdx in grid[i - 1].indices {
                    for pulseIdx in grid[i - 1][psIdx].pulses.indices {
                        let parentPulseDur = grid[i - 1][psIdx].pulseDur
                        let parentFrontWeighted = grid[i - 1][psIdx].frontWeighted
                        switch h {
                        case .count(let n):
                            let parent = grid[i - 1][psIdx].pulses[pulseIdx]
                            let (ps, aff) = PulseStructure.fromPulse(parent, duration: parentPulseDur, size: n, layer: i)
                            layerPSs.append(attach(ps, affiliation: aff, parentAt: (i - 1, psIdx, pulseIdx)))
                        case .segments(let segs):
                            let summed = segs.reduce(0, +)
                            let beatDur = parentPulseDur / Double(summed)
                            for (k, subH) in segs.enumerated() {
                                let parent = grid[i - 1][psIdx].pulses[pulseIdx]
                                let sharesParent = parentFrontWeighted ? k == 0 : k == segs.count - 1
                                if sharesParent {
                                    let (ps, aff) = PulseStructure.fromPulse(parent, duration: beatDur * Double(subH),
                                                                             size: subH, frontWeighted: parentFrontWeighted, layer: i)
                                    layerPSs.append(attach(ps, affiliation: aff, parentAt: (i - 1, psIdx, pulseIdx)))
                                } else {
                                    let start = parent.realTime + beatDur * Double(segs.prefix(k).reduce(0, +))
                                    layerPSs.append(PulseStructure(tempo: 60 / beatDur, size: subH, startTime: start,
                                                                   layer: i, parentPulseID: parent.uniqueId,
                                                                   primary: false, segmentedMeterIdx: k, meterId: meterId))
                                }
                            }
                        }
                    }
                }
            }
            grid.append(layerPSs)
        }
        return grid
    }

    // MARK: - Queries

    /// The leaves: every pulse of the deepest layer, in time order.
    public var allPulses: [Pulse] {
        guard let last = pulseStructures.last else { return [] }
        return last.flatMap(\.pulses)
    }

    public var allCorporealPulses: [Pulse] { allPulses.filter(\.corporeal) }
    public var allPulseStructures: [PulseStructure] { pulseStructures.flatMap { $0 } }
    public var realTimes: [Double] { allPulses.map(\.realTime) }
    public var realCorpTimes: [Double] { allCorporealPulses.map(\.realTime) }

    public var cycleDur: Double {
        guard let first = hierarchy.first, tempo != 0 else { return 0 }
        return 60 * Double(first.total) / tempo
    }

    public var durTot: Double { cycleDur * Double(repetitions) }

    /// Total pulses in one cycle: the product of every level's size.
    public func getPulsesPerCycle() -> Int {
        hierarchy.reduce(1) { $0 * $1.total }
    }

    /// The matra-level pulses — what the metronome clicks.
    public var matraPulses: [Pulse] { allPulses.filter { $0.lowestLayer == 0 } }

    /// The matra indices within a cycle that begin a vibhaga, from `hierarchy[0]` or, failing
    /// that, the tala preset (Synths.vue:637-690).
    public var vibhagIndices: (indices: Set<Int>, matrasPerCycle: Int) {
        var structure: [Int]? = hierarchy.first?.segmentsOrNil
        if structure == nil, let talaName, let preset = Meter.talaPresets[talaName] {
            structure = preset.hierarchy.first?.segmentsOrNil
        }
        guard let structure else { return ([], 0) }
        var indices: Set<Int> = [0]
        var cumSum = 0
        for v in structure {
            cumSum += v
            indices.insert(cumSum)
        }
        return (indices, cumSum)
    }

    public mutating func limitRealTemporalCorporeality(_ start: Double, _ end: Double) {
        guard let lastLayer = pulseStructures.indices.last else { return }
        for psIdx in pulseStructures[lastLayer].indices {
            for i in pulseStructures[lastLayer][psIdx].pulses.indices {
                let t = pulseStructures[lastLayer][psIdx].pulses[i].realTime
                pulseStructures[lastLayer][psIdx].pulses[i].corporeal = !(t < start || t > end)
            }
        }
        relCorpLims = [start - startTime, end - startTime]
        propCorpLims = durTot == 0 ? [0, 1] : relCorpLims.map { $0 / durTot }
    }

    public mutating func limitRelTemporalCorporeality(_ relStart: Double, _ relEnd: Double) {
        limitRealTemporalCorporeality(startTime + relStart, startTime + relEnd)
    }

    // MARK: - Wire

    static let knownKeys: Set<String> = [
        "uniqueId", "hierarchy", "startTime", "tempo", "repetitions", "pulseStructures",
        "talaName", "vibhaga",
    ]

    public static func fromJSON(_ obj: JSONValue) -> Meter {
        Meter(hierarchy: (obj.array("hierarchy") ?? []).map(HierarchyLevel.from),
              startTime: obj.double("startTime") ?? 0,
              tempo: obj.double("tempo") ?? 60,
              uniqueId: obj.string("uniqueId"),
              repetitions: obj.int("repetitions") ?? 1,
              pulseStructures: obj.array("pulseStructures")?.map { layer in
                  (layer.arrayValue ?? []).map { PulseStructure(loading: $0) }
              },
              talaName: obj.string("talaName"),
              vibhaga: obj.array("vibhaga")?.map(VibhagaBeat.from),
              extra: obj.extras(excluding: knownKeys))
    }

    public func toJSON() -> JSONValue {
        jsonObject([
            ("uniqueId", .string(uniqueId)),
            ("hierarchy", .array(hierarchy.map(\.json))),
            ("startTime", .number(startTime)),
            ("tempo", .number(tempo)),
            ("repetitions", .number(Double(repetitions))),
            ("pulseStructures", .array(pulseStructures.map { layer in
                .array(layer.map { $0.toJSON() })
            })),
            ("talaName", .optional(talaName)),
            ("vibhaga", .array(vibhaga.map(\.json))),
        ], extra: extra)
    }
}
