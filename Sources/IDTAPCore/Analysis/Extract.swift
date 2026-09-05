// The "ending sequences" extractor (server/extract.ts DN_Extractor): segments a track, turns
// each segment into its pitch sequence, and lays the segments out as spreadsheet rows grouped
// by their last N pitches. Row construction only; no workbook.

import Foundation

public enum ExtractSegmentation: String, Sendable, CaseIterable {
    case userDefined = "user-defined"
    case silence = "silence"
    case chikari = "chikari"
    case melodicDiscontinuity = "melodic discontinuity"
}

public struct ExtractOptions: Equatable, Sendable {
    public var segmentation: ExtractSegmentation = .userDefined
    public var pitchRepresentation: PitchOutputType = .pitchNumber
    public var endSequenceLength: Int = 3
    public var track: Int = 0
    public init() {}
}

public struct ExtractSegment: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var trajectories: [Trajectory]
}

public struct SegmentOutput: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var pitches: [PitchValue]
}

/// A spreadsheet cell as the extractor writes it.
public enum ExcelCell: Equatable, Sendable, CustomStringConvertible {
    case empty
    case string(String)
    case number(Double)
    case link(text: String, url: String)

    public var description: String {
        switch self {
        case .empty: return ""
        case .string(let s): return s
        case .number(let n): return jsNumberString(n)
        case .link(let t, _): return t
        }
    }
    public var json: JSONValue {
        switch self {
        case .empty: return .string("")
        case .string(let s): return .string(s)
        case .number(let n): return .number(n)
        case .link(let t, let u): return .object(["text": .string(t), "hyperlink": .string(u)])
        }
    }
    static func of(_ v: PitchValue) -> ExcelCell {
        switch v {
        case .silence: return .string("silence")
        case .number(let n): return .number(Double(n))
        case .string(let s): return .string(s)
        }
    }
}

public struct ExcelSheet: Equatable, Sendable {
    public var title: String
    /// Row-major; rows 1–6 are the boilerplate, row 7 the header, data from row 8 (as in the
    /// workbook, where columns A–B are blank and C–E hold segment / start / end).
    public var rows: [[ExcelCell]]
}

/// utils.ts `displayTime`: m:ss, or h:mm:ss when there are hours; seconds rounded.
public func displayTime(_ dur: Double) -> String {
    let hours = Int(floor(dur / 3600))
    let minutes = Int(floor((dur - Double(hours) * 3600) / 60))
    var seconds = Int((dur.truncatingRemainder(dividingBy: 60)).rounded())
    if seconds == 60 { seconds = 60 }   // the reference rounds without carrying; keep it
    let ss = seconds < 10 ? "0\(seconds)" : "\(seconds)"
    if hours != 0 {
        let mm = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        return "\(hours):\(mm):\(ss)"
    }
    return "\(minutes):\(ss)"
}

public struct Extractor: Sendable {
    public let piece: Piece
    public let options: ExtractOptions

    public init(piece: Piece, options: ExtractOptions = ExtractOptions()) throws {
        self.piece = piece
        self.options = options
        guard piece.phraseGrid.indices.contains(options.track) else { throw QueryError.message("no track \(options.track)") }
        if options.pitchRepresentation == .scaleDegree || options.pitchRepresentation == .octavedScaleDegree {
            let r = piece.raga
            let swaras = r.getPitches(low: r.fundamental, high: r.fundamental * 2 - 1).map(\.swara)
            if Set(swaras).count != swaras.count { throw QueryError.message("Duplicate swara found in raga") }
        }
    }

    private var phrases: [Phrase] { piece.phraseGrid[options.track] }

    private func absStart(_ t: Trajectory) -> Double { (phrases[t.phraseIdx ?? 0].startTime ?? 0) + (t.startTime ?? 0) }
    private func absEnd(_ t: Trajectory) -> Double { (phrases[t.phraseIdx ?? 0].startTime ?? 0) + (t.endTime ?? 0) }

    /// `segments`: by phrase, by silence, by chikari strum (sitar only), or wherever the melody
    /// jumps between trajectories.
    public var segments: [ExtractSegment] {
        get throws {
            switch options.segmentation {
            case .userDefined:
                return phrases.map { ExtractSegment(start: $0.startTime ?? 0, end: ($0.startTime ?? 0) + ($0.durTot ?? 0), trajectories: $0.trajectories) }
            case .silence:
                var out: [ExtractSegment] = []
                var current: [Trajectory] = []
                var start = 0.0
                for traj in piece.allTrajectories(track: options.track) {
                    if traj.id == 12 {
                        if !current.isEmpty {
                            out.append(ExtractSegment(start: start, end: absEnd(traj), trajectories: current))
                            current = []
                        }
                    } else {
                        if current.isEmpty { start = absStart(traj) }
                        current.append(traj)
                    }
                }
                // As in the reference, a trailing run without a closing silence has no end recorded.
                if !current.isEmpty { out.append(ExtractSegment(start: start, end: absEnd(current[current.count - 1]), trajectories: current)) }
                return out
            case .chikari:
                guard piece.instrumentation[options.track] == .sitar else { throw QueryError.message("Chikari segmentation is only available for Sitar") }
                let chikariTimes = phrases.flatMap { ph in ph.chikaris.keys.compactMap { jsNumber($0) ?? Double($0) }.map { $0 + (ph.startTime ?? 0) } }.sorted()
                let trajs = piece.allTrajectories(track: options.track)
                let plucks = trajs.enumerated().filter { $0.element.articulations["0.00"]?.name == "pluck" }
                    .map { (time: absStart($0.element), idx: $0.offset) }
                var out: [ExtractSegment] = []
                var current: [Trajectory] = []
                var chikIdx = 0
                func flush() {
                    guard let f = current.first, let l = current.last else { return }
                    out.append(ExtractSegment(start: absStart(f), end: absEnd(l), trajectories: current))
                    current = []
                }
                for p in plucks {
                    while chikIdx < chikariTimes.count && p.time >= chikariTimes[chikIdx] {
                        flush()
                        chikIdx += 1
                    }
                    current.append(trajs[p.idx])
                }
                flush()
                return out
            case .melodicDiscontinuity:
                var out: [ExtractSegment] = []
                var current: [Trajectory] = []
                func flush() {
                    guard let f = current.first, let l = current.last else { return }
                    out.append(ExtractSegment(start: absStart(f), end: absEnd(l), trajectories: current))
                }
                for traj in piece.allTrajectories(track: options.track) {
                    if traj.id == 12 {
                        if !current.isEmpty { flush(); current = [] }
                    } else if let last = current.last, last.logFreqs.last != traj.logFreqs.first {
                        flush()
                        current = [traj]
                    } else {
                        current.append(traj)
                    }
                }
                if !current.isEmpty { flush() }
                return out
            }
        }
    }

    /// `segmentOutputs`: each segment's pitch sequence (silences dropped; a repeated pitch only
    /// kept when re-articulated).
    public var segmentOutputs: [SegmentOutput] {
        get throws {
            try segments.map { seg in
                let pts = Analysis.pitchTimes(seg.trajectories, outputType: options.pitchRepresentation)
                var kept: [PitchValue] = []
                for (i, pt) in pts.enumerated() {
                    if pt.pitch == .silence { continue }
                    if i > 0, pts[i - 1].pitch == pt.pitch, !pt.articulation { continue }
                    kept.append(pt.pitch)
                }
                return SegmentOutput(start: seg.start, end: seg.end, pitches: kept)
            }
        }
    }

    public var allEnds: [[PitchValue]] {
        get throws { try segmentOutputs.map { Array($0.pitches.suffix(options.endSequenceLength)) }.filter { $0.count == options.endSequenceLength } }
    }

    /// Ending → the segments that end with it, in segment order.
    public var uniqueEndsDict: [[PitchValue]: [Int]] {
        get throws {
            var d: [[PitchValue]: [Int]] = [:]
            for (i, s) in try segmentOutputs.enumerated() {
                let end = Array(s.pitches.suffix(options.endSequenceLength))
                if end.count == options.endSequenceLength { d[end, default: []].append(i) }
            }
            return d
        }
    }

    /// Distinct endings, most frequent first (first appearance breaks ties).
    public var uniqueEnds: [[PitchValue]] {
        get throws {
            let d = try uniqueEndsDict
            var seen: [[PitchValue]] = []
            for e in try allEnds where !seen.contains(e) { seen.append(e) }
            return seen.enumerated().sorted { a, b in
                let ca = d[a.element]!.count, cb = d[b.element]!.count
                return ca != cb ? ca > cb : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// Each segment's pitches cut, from the end backwards, into runs with no repeated pitch;
    /// the ending sequence is the last run.
    public var backPropagatedFromEndsPitchSubSegments: [[[PitchValue]]] {
        get throws {
            try segmentOutputs.map { s in
                let pitches = s.pitches
                var subs: [[PitchValue]] = [Array(pitches.suffix(options.endSequenceLength))]
                var idx = pitches.count - options.endSequenceLength - 1
                var temp: [PitchValue] = []
                while idx >= 0 {
                    let p = pitches[idx]
                    if temp.contains(p) { subs.append(temp); temp = [p] } else { temp.insert(p, at: 0) }
                    idx -= 1
                }
                if !temp.isEmpty { subs.append(temp) }
                return subs.reversed()
            }
        }
    }

    /// The sub-segments padded (right-aligned) so that each column of runs lines up.
    public var evenlyInsertedBackPropagatedFromEndsPitchSubSegments: [[[PitchValue]]] {
        get throws {
            let segmented = try backPropagatedFromEndsPitchSubSegments
            let longest = segmented.map(\.count).max() ?? 0
            var maxLens = [Int](repeating: 0, count: longest)
            for seg in segmented { for (i, sub) in seg.enumerated() { let r = longest - seg.count + i; maxLens[r] = max(maxLens[r], sub.count) } }
            return segmented.map { seg in
                seg.enumerated().map { i, sub in
                    let r = longest - seg.count + i
                    return sub.count < maxLens[r] ? [PitchValue](repeating: .string(""), count: maxLens[r] - sub.count) + sub : sub
                }
            }
        }
    }

    // MARK: Sheets

    public var boilerplate: [[ExcelCell]] {
        let id = piece.id ?? ""
        return [
            [.string("Soloist"), .string(piece.soloist ?? "")],
            [.string("Raag"), .string(piece.raga.name)],
            [.string("Transcription ID"), .string(id)],
            [.link(text: "Swara.Studio Editor", url: "https://swara.studio/editor?id=\(id)")],
            [.string("Segmentation Method"), .string(options.segmentation.rawValue)],
            [.string("Pitch Representation"), .string(options.pitchRepresentation.rawValue)],
        ]
    }

    static let header: [ExcelCell] = [.empty, .empty, .string("Segment"), .string("Start"), .string("End")]

    private func segmentRow(_ idx: Int, _ s: SegmentOutput, padding: Int, cells: [ExcelCell]) -> [ExcelCell] {
        [.empty, .empty, .number(Double(idx + 1)), .string(displayTime(s.start)), .string(displayTime(s.end))]
            + [ExcelCell](repeating: .empty, count: max(padding, 0)) + cells
    }

    /// "Segments separated": one pitch per column, optionally right-aligned.
    public func separatedSegmentSheet(title: String, endAligned: Bool = false) throws -> ExcelSheet {
        let outs = try segmentOutputs
        let maxPitches = outs.map(\.pitches.count).max() ?? 0
        let rows = outs.enumerated().map { i, s in
            segmentRow(i, s, padding: endAligned ? maxPitches - s.pitches.count : 0, cells: s.pitches.map(ExcelCell.of))
        }
        return ExcelSheet(title: title, rows: boilerplate + [Extractor.header] + rows)
    }

    /// "Segments combined": the pitches joined with ", " in one cell.
    public func combinedSegmentSheet(title: String) throws -> ExcelSheet {
        let rows = try segmentOutputs.enumerated().map { i, s in
            segmentRow(i, s, padding: 0, cells: [.string(s.pitches.map(\.description).joined(separator: ", "))])
        }
        return ExcelSheet(title: title, rows: boilerplate + [Extractor.header] + rows)
    }

    /// "Ending Sequences": segments grouped by ending (most common first), right-aligned so the
    /// endings share columns.
    public func endingSequencesSheet(title: String = "Ending Sequences") throws -> ExcelSheet {
        let outs = try segmentOutputs
        let longest = outs.map(\.pitches.count).max() ?? 0
        var rows: [[ExcelCell]] = []
        let dict = try uniqueEndsDict
        for end in try uniqueEnds {
            for segIdx in dict[end] ?? [] {
                let s = outs[segIdx]
                rows.append(segmentRow(segIdx, s, padding: longest - s.pitches.count, cells: s.pitches.map(ExcelCell.of)))
            }
        }
        return ExcelSheet(title: title, rows: boilerplate + [Extractor.header] + rows)
    }

    /// "Aligned Segmented Ending Sequences with Inserts": the back-propagated runs, either
    /// separated by `insertString` or padded to align (`aligned`).
    public func segmentedEndingSequencesSheet(title: String, insertString: String = ",", aligned: Bool = true) throws -> ExcelSheet {
        let outs = try segmentOutputs
        let withInserts: [[PitchValue]]
        if aligned {
            withInserts = try evenlyInsertedBackPropagatedFromEndsPitchSubSegments.map { $0.flatMap { $0 } }
        } else {
            withInserts = try backPropagatedFromEndsPitchSubSegments.map { seg in
                seg.enumerated().flatMap { i, sub in i == seg.count - 1 ? sub : sub + [.string(insertString)] }
            }
        }
        let longest = withInserts.map(\.count).max() ?? 0
        var rows: [[ExcelCell]] = []
        let dict = try uniqueEndsDict
        for end in try uniqueEnds {
            for segIdx in dict[end] ?? [] {
                rows.append(segmentRow(segIdx, outs[segIdx], padding: longest - withInserts[segIdx].count, cells: withInserts[segIdx].map(ExcelCell.of)))
            }
        }
        return ExcelSheet(title: title, rows: boilerplate + [Extractor.header] + rows)
    }

    /// The five sheets `createWorkbook` builds, in its order.
    public func sheets() throws -> [ExcelSheet] {
        [try separatedSegmentSheet(title: "Segments separated"),
         try separatedSegmentSheet(title: "Segments separated end aligned", endAligned: true),
         try combinedSegmentSheet(title: "Segments combined"),
         try endingSequencesSheet(),
         try segmentedEndingSequencesSheet(title: "Aligned Segmented Ending Sequences with Inserts", insertString: ",", aligned: true)]
    }
}

public extension Piece {
    /// The extractor's five sheets as rows of cells.
    func excelRows(options: ExtractOptions = ExtractOptions()) throws -> [ExcelSheet] {
        try Extractor(piece: self, options: options).sheets()
    }

    /// The same content as JSON: `{"sheets": [{"title", "rows": [[cell]]}], "segments": [...]}`.
    func jsonExport(options: ExtractOptions = ExtractOptions()) throws -> JSONValue {
        let ex = try Extractor(piece: self, options: options)
        let sheets = try ex.sheets().map { s in
            JSONValue.object(["title": .string(s.title), "rows": .array(s.rows.map { .array($0.map(\.json)) })])
        }
        let segments = try ex.segmentOutputs.map { s in
            JSONValue.object(["start": .number(s.start), "end": .number(s.end),
                              "pitches": .array(s.pitches.map { ExcelCell.of($0).json })])
        }
        return .object(["segmentation": .string(options.segmentation.rawValue),
                        "pitchRepresentation": .string(options.pitchRepresentation.rawValue),
                        "endSequenceLength": .number(Double(options.endSequenceLength)),
                        "segments": .array(segments), "sheets": .array(sheets)])
    }
}
