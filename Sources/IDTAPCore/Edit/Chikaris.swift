// insertNewChikari (TranscriptionLayer.vue:7574), the Backspace removal (:5497), nudgeChikari
// (:5921) and piece.ts allDisplayChikaris (:1176). A chikari is keyed on its phrase by the
// phrase-relative time rounded to 10 ms, spelled as JavaScript spells the number ("0.5").

import Foundation

public struct ChikariDisplay: Equatable, Sendable {
    public var time: Double
    public var phraseTimeKey: String
    public var phraseIdx: Int
    public var track: Int
    public var uniqueId: String
}

public extension Piece {

    static func chikariKey(phraseTime: Double) -> String {
        jsNumberString((100 * phraseTime).rounded() / 100)
    }

    /// All chikaris of a track in phrase order, with absolute times.
    func allDisplayChikaris(track: Int) -> [ChikariDisplay] {
        guard phraseGrid.indices.contains(track) else { return [] }
        var out: [ChikariDisplay] = []
        for (p, phrase) in phraseGrid[track].enumerated() {
            for (key, c) in phrase.chikaris.sorted(by: { ($0.key.count, $0.key) < ($1.key.count, $1.key) }) {
                let t = jsNumber(key) ?? Double(key) ?? 0
                out.append(ChikariDisplay(time: (phrase.startTime ?? 0) + t, phraseTimeKey: key,
                                          phraseIdx: p, track: track, uniqueId: c.uniqueId))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Adds a chikari to the phrase at absolute `time`; returns its key on the phrase. A chikari
    /// already at that key is replaced, as the web's object assignment does.
    @discardableResult
    mutating func insertChikari(track: Int, phraseIdx: Int, at time: Double) throws -> String {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        let key = Piece.chikariKey(phraseTime: time - (phraseGrid[track][phraseIdx].startTime ?? 0))
        phraseGrid[track][phraseIdx].chikaris[key] = Chikari(fundamental: raga.fundamental)
        return key
    }

    mutating func removeChikari(track: Int, phraseIdx: Int, key: String) throws {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        guard phraseGrid[track][phraseIdx].chikaris.removeValue(forKey: key) != nil else {
            throw EditError.notEditable("no chikari at \(key)")
        }
    }

    /// Removes the chikari with this uniqueId wherever it is.
    mutating func removeChikari(uniqueId: String) throws {
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices {
                if let key = phraseGrid[t][p].chikaris.first(where: { $0.value.uniqueId == uniqueId })?.key {
                    phraseGrid[t][p].chikaris.removeValue(forKey: key)
                    return
                }
            }
        }
        throw EditError.notEditable("no chikari \(uniqueId)")
    }

    /// Moves a chikari by `amount` seconds within its phrase (the web nudges by ±0.01);
    /// returns the new key. The key stays on the phrase even when it leaves its time range,
    /// as in the web.
    @discardableResult
    mutating func nudgeChikari(track: Int, phraseIdx: Int, key: String, by amount: Double) throws -> String {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        guard let c = phraseGrid[track][phraseIdx].chikaris[key], let t = jsNumber(key) ?? Double(key) else {
            throw EditError.notEditable("no chikari at \(key)")
        }
        let newKey = Piece.chikariKey(phraseTime: t + amount)
        phraseGrid[track][phraseIdx].chikaris.removeValue(forKey: key)
        phraseGrid[track][phraseIdx].chikaris[newKey] = c
        return newKey
    }
}
