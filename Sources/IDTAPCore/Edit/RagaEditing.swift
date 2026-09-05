// Raga rule-set and tuning editing, as EditorAudioPlayer.vue's tuning panel does it
// (updateTuning / resetTunings / instantiateTuning → piece.realignPitches) and as a rule
// profile edit lands on a piece (RaagEditor.vue saves profiles server-side; `graftRuleSet`
// applies them at load; here the same change can be made on a loaded piece).

import Foundation

public extension Raga {

    /// Whether a swara (0 = sa … 6 = ni) has this variant. `variant` is ignored for sa and pa.
    func hasRule(swara: Int, lowered: Bool? = nil) -> Bool {
        guard ruleSet.indices.contains(swara) else { return false }
        switch ruleSet[swara] {
        case .single(let p): return p
        case .variants(let l, let r): return lowered == true ? l : (lowered == false ? r : (l || r))
        }
    }

    /// The equal-tempered ratios for the current rule set (the panel's `ETRatios`).
    var equalTemperedRatios: [Double] { Raga.generateRatios(ruleSet: ruleSet) }

    /// Re-derives the flat `ratios` from `tuning` for the current rule set, so the count always
    /// matches `ruleSetNumPitches` and `stratifiedRatios` keeps using the stored ratios.
    mutating func regenerateRatiosFromTuning() {
        var out: [Double] = []
        for (sIdx, rule) in ruleSet.enumerated() {
            let t = tuning[sIdx]
            switch rule {
            case .single(let present): if present { out.append(t.singleValue) }
            case .variants(let l, let r):
                if l { out.append(t.lowered) }
                if r { out.append(t.raised) }
            }
        }
        ratios = out
    }

    /// Turns a variant of a swara on or off. The tuning of every other degree is untouched; the
    /// flat ratios are regenerated from `tuning` so the count-mismatch guard never has to fire.
    /// DIVERGENCE (deliberate): the reference regenerates from equal temperament (`setRatios`)
    /// only at construction and otherwise leaves `ratios` misaligned; the guard then serves the
    /// tuning's values, which is the same frequencies this produces directly.
    mutating func setRule(swara: Int, lowered: Bool? = nil, present: Bool) throws {
        guard ruleSet.indices.contains(swara) else { throw EditError.notEditable("no swara \(swara)") }
        switch ruleSet[swara] {
        case .single:
            ruleSet[swara] = .single(present)
        case .variants(let l, let r):
            guard let lowered else { throw EditError.notEditable("swara \(swara) has lowered and raised variants; say which") }
            ruleSet[swara] = lowered ? .variants(lowered: present, raised: r) : .variants(lowered: l, raised: present)
        }
        regenerateRatiosFromTuning()
    }

    /// Writes one ratio into both `ratios` and `tuning` (the panel's `updateTuning`).
    mutating func setRatio(at ratioIdx: Int, _ ratio: Double) throws {
        guard ratios.indices.contains(ratioIdx), let (swara, variant) = ratioIdxToTuningTuple(ratioIdx) else {
            throw EditError.notEditable("no ratio \(ratioIdx)")
        }
        ratios[ratioIdx] = ratio
        switch variant {
        case .none: tuning[swara] = .single(ratio)
        case .lowered: tuning[swara] = .variants(lowered: ratio, raised: tuning[swara].raised)
        case .raised: tuning[swara] = .variants(lowered: tuning[swara].lowered, raised: ratio)
        }
    }

    /// The panel's slider: a deviation in cents from the equal-tempered degree.
    mutating func setCentsDeviation(at ratioIdx: Int, cents: Double) throws {
        let et = equalTemperedRatios
        guard et.indices.contains(ratioIdx) else { throw EditError.notEditable("no ratio \(ratioIdx)") }
        try setRatio(at: ratioIdx, et[ratioIdx] * pow(2, cents / 1200))
    }

    func centsDeviation(at ratioIdx: Int) -> Double? {
        let et = equalTemperedRatios
        guard et.indices.contains(ratioIdx), ratios.indices.contains(ratioIdx) else { return nil }
        return 1200 * log2(ratios[ratioIdx] / et[ratioIdx])
    }

    /// `resetTunings`: every degree back to equal temperament.
    mutating func resetTunings() {
        ratios = equalTemperedRatios
        for (i, r) in ratios.enumerated() { try? setRatio(at: i, r) }
    }
}

public extension Phrase {
    /// phrase.ts `realignPitches`: every pitch takes the raga's current ratios (frequency may
    /// move; swara/oct/raised/offset stay).
    mutating func realignPitches() {
        guard let r = raga?.stratifiedRatios else { return }
        for s in trajectoryGrid.indices {
            for i in trajectoryGrid[s].indices {
                for p in trajectoryGrid[s][i].pitches.indices { trajectoryGrid[s][i].pitches[p].ratios = r }
            }
        }
    }
}

public extension Piece {

    mutating func realignPitches() {
        putRagaInPhrase()
        for t in phraseGrid.indices { for p in phraseGrid[t].indices { phraseGrid[t][p].realignPitches() } }
    }

    /// EditorComponent `updateSaFreq`: `updateFundamental` on the piece (raga and every pitch).
    mutating func setSaFrequency(_ frequency: Double) throws {
        guard frequency > 0, frequency.isFinite else { throw EditError.notEditable("fundamental must be positive") }
        updateFundamental(frequency)
    }

    /// A rule toggle followed by the panel's `instantiateTuning` (realign every pitch).
    mutating func setRagaRule(swara: Int, lowered: Bool? = nil, present: Bool) throws {
        try raga.setRule(swara: swara, lowered: lowered, present: present)
        realignPitches()
    }

    mutating func setRagaCentsDeviation(at ratioIdx: Int, cents: Double) throws {
        try raga.setCentsDeviation(at: ratioIdx, cents: cents)
        realignPitches()
    }

    mutating func setRagaRatio(at ratioIdx: Int, _ ratio: Double) throws {
        try raga.setRatio(at: ratioIdx, ratio)
        realignPitches()
    }

    mutating func resetRagaTunings() {
        raga.resetTunings()
        realignPitches()
    }
}
