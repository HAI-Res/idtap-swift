// Assemblages (src/ts/model/assemblage.ts): a named collection of a track's phrases, some of
// them threaded onto labelled strands. The Piece stores only descriptors; every edit here loads
// the assemblage from its descriptor, mutates it, and writes the descriptor back
// (AssemblageEditor.vue does the same after each operation).

import Foundation

public struct Strand: Equatable, Sendable {
    public var label: String
    public var phraseIDs: [String]
    public var id: String

    public init(label: String, phraseIDs: [String] = [], id: String? = nil) {
        self.label = label
        self.phraseIDs = phraseIDs
        self.id = id ?? UUID().uuidString
    }

    mutating func addPhrase(_ phraseId: String) throws {
        guard !phraseIDs.contains(phraseId) else {
            throw MeterError.message("Phrase with UUID \(phraseId) already exists in strand \(label)")
        }
        phraseIDs.append(phraseId)
    }

    mutating func removePhrase(_ phraseId: String) throws {
        guard let idx = phraseIDs.firstIndex(of: phraseId) else {
            throw MeterError.message("Phrase with UUID \(phraseId) not found in strand \(label)")
        }
        phraseIDs.remove(at: idx)
    }
}

public struct Assemblage: Equatable, Sendable {
    public var instrument: Instrument
    public var name: String
    public var id: String
    /// Every phrase in the assemblage, in the order added (strand members and loose ones).
    public var phraseIDs: [String]
    public var strands: [Strand]

    public init(instrument: Instrument, name: String, id: String? = nil) {
        self.instrument = instrument
        self.name = name
        self.id = id ?? UUID().uuidString
        self.phraseIDs = []
        self.strands = []
    }

    // MARK: Operations (assemblage.ts)

    @discardableResult
    public mutating func addStrand(_ label: String, id: String? = nil) throws -> String {
        guard !strands.contains(where: { $0.label == label }) else {
            throw MeterError.message("Strand with label \(label) already exists")
        }
        let s = Strand(label: label, id: id)
        strands.append(s)
        return s.id
    }

    public mutating func removeStrand(_ strandId: String) throws {
        guard let idx = strands.firstIndex(where: { $0.id == strandId }) else {
            throw MeterError.message("Strand with id \(strandId) not found")
        }
        strands.remove(at: idx)
    }

    public mutating func renameStrand(_ strandId: String, _ label: String) throws {
        guard let idx = strands.firstIndex(where: { $0.id == strandId }) else {
            throw MeterError.message("Strand with id \(strandId) not found")
        }
        strands[idx].label = label
    }

    /// Adds a phrase, loose or onto a strand.
    public mutating func addPhrase(_ phraseId: String, strandId: String? = nil) throws {
        guard !phraseIDs.contains(phraseId) else {
            throw MeterError.message("Phrase with UUID \(phraseId) already exists in assemblage")
        }
        if let strandId {
            guard let idx = strands.firstIndex(where: { $0.id == strandId }) else {
                throw MeterError.message("Strand with id \(strandId) not found")
            }
            phraseIDs.append(phraseId)
            try strands[idx].addPhrase(phraseId)
        } else {
            phraseIDs.append(phraseId)
        }
    }

    public mutating func removePhrase(_ phraseId: String) throws {
        guard let idx = phraseIDs.firstIndex(of: phraseId) else {
            throw MeterError.message("Phrase with UUID \(phraseId) not found in assemblage")
        }
        for i in strands.indices where strands[i].phraseIDs.contains(phraseId) { try strands[i].removePhrase(phraseId) }
        phraseIDs.remove(at: idx)
    }

    /// Moves a phrase to a strand; a nil or unknown target makes it loose.
    public mutating func movePhraseToStrand(_ phraseId: String, _ targetStrandId: String?) throws {
        let source = strands.firstIndex { $0.phraseIDs.contains(phraseId) }
        let target = targetStrandId.flatMap { t in strands.firstIndex { $0.id == t } }
        guard let target else {
            if let source { try strands[source].removePhrase(phraseId) }
            return
        }
        guard let source else {
            guard phraseIDs.contains(phraseId) else {
                throw MeterError.message("Phrase with UUID \(phraseId) not found in assemblage")
            }
            try strands[target].addPhrase(phraseId)
            return
        }
        try strands[source].removePhrase(phraseId)
        try strands[target].addPhrase(phraseId)
    }

    /// Phrases on no strand, in the order added (the reference sorts by start time; use
    /// `loosePhrases(in:)` for that).
    public var loosePhraseIDs: [String] {
        phraseIDs.filter { id in !strands.contains { $0.phraseIDs.contains(id) } }
    }

    // MARK: Resolution against a piece

    public func phrase(_ id: String, in piece: Piece) -> Phrase? {
        for track in piece.phraseGrid { if let p = track.first(where: { $0.uniqueId == id }) { return p } }
        return nil
    }

    public func loosePhrases(in piece: Piece) -> [Phrase] {
        loosePhraseIDs.compactMap { phrase($0, in: piece) }.sorted { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
    }

    public func phrases(ofStrand strandId: String, in piece: Piece) -> [Phrase] {
        guard let s = strands.first(where: { $0.id == strandId }) else { return [] }
        return s.phraseIDs.compactMap { phrase($0, in: piece) }.sorted { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
    }

    // MARK: Descriptor (shared/types.ts AssemblageDescriptor)

    public var descriptor: JSONValue { descriptor(in: nil) }

    /// With a piece, loose phrase ids are written in start-time order as the reference's
    /// `loosePhrases` getter sorts them; without one, in the order added.
    public func descriptor(in piece: Piece?) -> JSONValue {
        let loose = piece.map { loosePhrases(in: $0).map(\.uniqueId) } ?? loosePhraseIDs
        return .object([
            "instrument": .string(instrument.rawValue),
            "strands": .array(strands.map {
                .object(["label": .string($0.label), "phraseIDs": .strings($0.phraseIDs), "id": .string($0.id)])
            }),
            "name": .string(name),
            "id": .string(id),
            "loosePhraseIDs": .strings(loose),
        ])
    }

    /// `fromDescriptor`: rebuilds an assemblage, refusing phrase ids that are not in `phrases`.
    public static func fromDescriptor(_ d: JSONValue, phrases: [Phrase]) throws -> Assemblage {
        let known = Set(phrases.map(\.uniqueId))
        var a = Assemblage(instrument: Instrument(rawValue: d.string("instrument") ?? "") ?? .sitar,
                           name: d.string("name") ?? "", id: d.string("id"))
        for s in d.array("strands") ?? [] {
            let sid = try a.addStrand(s.string("label") ?? "", id: s.string("id"))
            for pid in s.strings("phraseIDs") ?? [] {
                guard known.contains(pid) else { throw MeterError.message("Phrase with UUID \(pid) not found") }
                try a.addPhrase(pid, strandId: sid)
            }
        }
        for pid in d.strings("loosePhraseIDs") ?? [] {
            guard known.contains(pid) else { throw MeterError.message("Loose phrase with UUID \(pid) not found") }
            try a.addPhrase(pid)
        }
        return a
    }
}

public extension Piece {

    /// piece.ts `assemblages`: every descriptor resolved against all phrases.
    func assemblages() throws -> [Assemblage] {
        let all = phraseGrid.flatMap { $0 }
        return try assemblageDescriptors.map { try Assemblage.fromDescriptor($0, phrases: all) }
    }

    func assemblage(id: String) throws -> Assemblage {
        guard let d = assemblageDescriptors.first(where: { $0.string("id") == id }) else {
            throw MeterError.message("Assemblage \(id) not found")
        }
        return try Assemblage.fromDescriptor(d, phrases: phraseGrid.flatMap { $0 })
    }

    /// Writes an assemblage's descriptor back over the stored one (AssemblageEditor does this
    /// after every operation).
    mutating func updateAssemblage(_ a: Assemblage) throws {
        guard let idx = assemblageDescriptors.firstIndex(where: { $0.string("id") == a.id }) else {
            throw MeterError.message("Assemblage descriptor not found")
        }
        assemblageDescriptors[idx] = a.descriptor(in: self)
    }

    @discardableResult
    mutating func createAssemblage(track: Int, name: String) throws -> String {
        guard instrumentation.indices.contains(track) else { throw EditError.noSuchPhrase(track: track, phraseIdx: 0) }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw MeterError.message("Please enter a valid assemblage name.") }
        let a = Assemblage(instrument: instrumentation[track], name: name.trimmingCharacters(in: .whitespaces))
        assemblageDescriptors.append(a.descriptor)
        return a.id
    }

    mutating func deleteAssemblage(id: String) throws {
        guard let idx = assemblageDescriptors.firstIndex(where: { $0.string("id") == id }) else {
            throw MeterError.message("Assemblage \(id) not found")
        }
        assemblageDescriptors.remove(at: idx)
    }

    mutating func renameAssemblage(id: String, _ name: String) throws {
        var a = try assemblage(id: id)
        a.name = name
        try updateAssemblage(a)
    }

    @discardableResult
    mutating func addStrand(toAssemblage id: String, label: String) throws -> String {
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { throw MeterError.message("Please enter a valid strand name.") }
        var a = try assemblage(id: id)
        let sid = try a.addStrand(label.trimmingCharacters(in: .whitespaces))
        try updateAssemblage(a)
        return sid
    }

    mutating func removeStrand(fromAssemblage id: String, strandId: String) throws {
        var a = try assemblage(id: id)
        try a.removeStrand(strandId)
        try updateAssemblage(a)
    }

    mutating func renameStrand(inAssemblage id: String, strandId: String, _ label: String) throws {
        var a = try assemblage(id: id)
        try a.renameStrand(strandId, label)
        try updateAssemblage(a)
    }

    mutating func addPhrase(toAssemblage id: String, phraseId: String, strandId: String? = nil) throws {
        var a = try assemblage(id: id)
        guard a.phrase(phraseId, in: self) != nil else { throw MeterError.message("Phrase with UUID \(phraseId) not found") }
        try a.addPhrase(phraseId, strandId: strandId)
        try updateAssemblage(a)
    }

    mutating func removePhrase(fromAssemblage id: String, phraseId: String) throws {
        var a = try assemblage(id: id)
        try a.removePhrase(phraseId)
        try updateAssemblage(a)
    }

    mutating func movePhrase(inAssemblage id: String, phraseId: String, toStrand strandId: String?) throws {
        var a = try assemblage(id: id)
        try a.movePhraseToStrand(phraseId, strandId)
        try updateAssemblage(a)
    }
}
