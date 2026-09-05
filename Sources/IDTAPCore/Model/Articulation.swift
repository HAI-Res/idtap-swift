// Articulation, Automation, Chikari, Group — the small sub-entities of a Trajectory/Phrase.
// Ported from `src/ts/model/{articulation,automation,chikari,group}.ts`.

import Foundation

/// Playing-technique marker attached to a trajectory at a normalised time key ("0.00", "0.5").
public struct Articulation: Equatable, Sendable {
    public var name: String       // pluck | hammer-on | hammer-off | slide | dampen | consonant
    public var stroke: String?
    public var hindi: String?
    public var ipa: String?
    public var engTrans: String?
    public var strokeNickname: String?
    public var extra: [String: JSONValue]

    public init(name: String = "pluck",
                stroke: String? = nil,
                hindi: String? = nil,
                ipa: String? = nil,
                engTrans: String? = nil,
                strokeNickname: String? = nil,
                extra: [String: JSONValue] = [:]) {
        self.name = name
        self.stroke = stroke
        self.hindi = hindi
        self.ipa = ipa
        self.engTrans = engTrans
        self.extra = extra
        if let strokeNickname {
            self.strokeNickname = strokeNickname
        } else if stroke == "d" {
            self.strokeNickname = "da"
        } else if stroke == "r" {
            self.strokeNickname = "ra"
        } else {
            self.strokeNickname = nil
        }
    }

    static let knownKeys: Set<String> = ["name", "stroke", "hindi", "ipa", "engTrans", "strokeNickname"]

    public static func fromJSON(_ obj: JSONValue) -> Articulation {
        Articulation(name: obj.string("name") ?? "pluck",
                     stroke: obj.string("stroke"),
                     hindi: obj.string("hindi"),
                     ipa: obj.string("ipa"),
                     engTrans: obj.string("engTrans"),
                     strokeNickname: obj.string("strokeNickname"),
                     extra: obj.extras(excluding: knownKeys))
    }

    /// TS has no `toJSON` here, so `JSON.stringify` writes the own properties that were actually
    /// assigned — which is exactly "name plus whichever optionals are set".
    public func toJSON() -> JSONValue {
        jsonObject([
            ("name", .string(name)),
            ("stroke", .optional(stroke)),
            ("hindi", .optional(hindi)),
            ("ipa", .optional(ipa)),
            ("engTrans", .optional(engTrans)),
            ("strokeNickname", .optional(strokeNickname)),
        ], extra: extra)
    }
}

/// A normalised (0…1 time, 0…1 value) automation lane, used for trajectory gain.
public struct Automation: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var normTime: Double
        public var value: Double
        public init(normTime: Double, value: Double) {
            self.normTime = normTime
            self.value = value
        }
    }

    public var values: [Point]

    public init(values: [Point] = []) {
        // An empty lane means unity across the whole trajectory.
        self.values = values.isEmpty
            ? [Point(normTime: 0, value: 1), Point(normTime: 1, value: 1)]
            : values
    }

    public mutating func addValue(normTime: Double, value: Double) {
        guard (0...1).contains(normTime), (0...1).contains(value) else { return }
        if let idx = values.firstIndex(where: { $0.normTime == normTime }) {
            values[idx].value = value
        } else {
            values.append(Point(normTime: normTime, value: value))
            values.sort { $0.normTime < $1.normTime }
        }
    }

    public func valueAtX(_ x: Double) -> Double {
        let idx = findLastIndex(values, where: { $0.normTime <= x })
        guard idx >= 0 else { return values.first?.value ?? 1 }
        if idx == values.count - 1 { return values[idx].value }
        let start = values[idx]
        let end = values[idx + 1]
        let span = end.normTime - start.normTime
        guard span != 0 else { return start.value }
        return start.value + (end.value - start.value) / span * (x - start.normTime)
    }

    /// `valueCt + 1` samples spanning [0, 1] inclusive, matching the WebAudio
    /// `setValueCurveAtTime` envelope the web app builds.
    public func generateValueCurve(valueDur: Double, duration: Double, max: Double = 1) -> [Float] {
        let valueCt = Int((duration / valueDur).rounded())
        guard valueCt > 0 else { return [Float(max * valueAtX(0))] }
        return (0...valueCt).map { Float(max * valueAtX(Double($0) / Double(valueCt))) }
    }

    public static func fromJSON(_ obj: JSONValue) -> Automation {
        let points = (obj.array("values") ?? []).map {
            Point(normTime: $0.double("normTime") ?? 0, value: $0.double("value") ?? 1)
        }
        return Automation(values: points)
    }

    public func toJSON() -> JSONValue {
        .object(["values": .array(values.map {
            .object(["normTime": .number($0.normTime), "value": .number($0.value)])
        })])
    }
}

/// A chikari (drone) event marker. PROP-3: canonical form is `{fundamental, uniqueId}` only —
/// the drone frequencies actually played come from `raga.chikariPitches`, not from here. Legacy
/// `pitches` are preserved on read so old rows round-trip.
public struct Chikari: Equatable, Sendable {
    public var fundamental: Double
    public var pitches: [Pitch]
    public var uniqueId: String
    public var extra: [String: JSONValue]

    public init(fundamental: Double = Pitch.defaultFundamental,
                pitches: [Pitch] = [],
                uniqueId: String = UUID().uuidString,
                extra: [String: JSONValue] = [:]) {
        self.fundamental = fundamental
        self.uniqueId = uniqueId
        self.extra = extra
        self.pitches = pitches.map { var p = $0; p.fundamental = fundamental; return p }
    }

    static let knownKeys: Set<String> = ["fundamental", "uniqueId", "pitches"]

    public static func fromJSON(_ obj: JSONValue) -> Chikari {
        Chikari(fundamental: obj.double("fundamental") ?? Pitch.defaultFundamental,
                pitches: (obj.array("pitches") ?? []).map { Pitch.fromJSON($0) },
                uniqueId: obj.string("uniqueId") ?? UUID().uuidString,
                extra: obj.extras(excluding: knownKeys))
    }

    public func toJSON() -> JSONValue {
        jsonObject([
            ("fundamental", .number(fundamental)),
            ("uniqueId", .string(uniqueId)),
        ], extra: extra)
    }
}

/// A run of adjacent trajectories on one string, cloneable for copy/paste.
///
/// The TS class holds live Trajectory references. Here it holds `uniqueId`s resolved through the
/// owning phrase — a group is a selection, not an owner, and keeping ids means a Piece stays a
/// plain value that can be snapshotted for undo.
public struct Group: Equatable, Sendable {
    public var id: String
    public var trajectoryUniqueIds: [String]
    /// The `num` each member carried in the JSON. `Piece.fromJSON` reconnects by this index into
    /// `phrase.trajectoryGrid[0]`, exactly as the TS loader does, because a legacy group's
    /// embedded trajectory copies are stale.
    public var trajectoryNums: [Int]
    public var extra: [String: JSONValue]

    public init(id: String = UUID().uuidString,
                trajectoryUniqueIds: [String] = [],
                trajectoryNums: [Int] = [],
                extra: [String: JSONValue] = [:]) {
        self.id = id
        self.trajectoryUniqueIds = trajectoryUniqueIds
        self.trajectoryNums = trajectoryNums
        self.extra = extra
    }

    static let knownKeys: Set<String> = ["trajectories", "id"]

    public static func fromJSON(_ obj: JSONValue) -> Group {
        let trajs = obj.array("trajectories") ?? []
        return Group(id: obj.string("id") ?? UUID().uuidString,
                     trajectoryUniqueIds: trajs.map { $0.string("uniqueId") ?? "" },
                     trajectoryNums: trajs.map { $0.int("num") ?? 0 },
                     extra: obj.extras(excluding: knownKeys))
    }

    /// Members are written out in full, as the web app does; the caller resolves them from the
    /// phrase so the copies are never stale.
    public func toJSON(resolving trajectories: [Trajectory]) -> JSONValue {
        let byId = Dictionary(trajectories.map { ($0.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
        let members = trajectoryUniqueIds.compactMap { byId[$0]?.toJSON() }
        return jsonObject([
            ("trajectories", .array(members)),
            ("id", .string(id)),
        ], extra: extra)
    }
}
