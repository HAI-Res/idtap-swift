import XCTest
@testable import IDTAPCore

/// Writes the pieces the app's scripted checks open, when asked:
///
///     IDTAP_EMIT_PIECES=<dir> [IDTAP_EMIT_MINUTES=10] swift test --filter PerfPieceEmitter
///
/// - `vocal-piece.json`: three short vocal phrases with silences (drag, phrase, number checks).
/// - `long-vocal.json`: a dense vocal piece of IDTAP_EMIT_MINUTES (default 10), about three
///   trajectories a second like a model transcription: bends, fixed notes, vibratos, Simple
///   Multiples and silences, with vowels and consonants, in 4–8 s phrases (IDTAP_PERF_TEST).
///
/// Skipped without IDTAP_EMIT_PIECES, so it costs nothing in a normal run.
final class PerfPieceEmitter: XCTestCase {
    func testEmitPieces() throws {
        guard let dir = ProcessInfo.processInfo.environment["IDTAP_EMIT_PIECES"] else {
            throw XCTSkip("set IDTAP_EMIT_PIECES=<dir> to write the test pieces")
        }
        let minutes = ProcessInfo.processInfo.environment["IDTAP_EMIT_MINUTES"].flatMap(Double.init) ?? 10
        try Self.vocalPiece().toJSON().serializedData()
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("vocal-piece.json"))
        try Self.longVocal(minutes: minutes).toJSON().serializedData()
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("long-vocal.json"))
    }

    static func p(_ s: Int) -> Pitch {
        // Swara index across octaves: 0…6 is the middle octave.
        let oct = Int((Double(s) / 7).rounded(.down))
        return EditFixtures.pitch(((s % 7) + 7) % 7, oct)
    }

    static func vocalPiece() -> Piece {
        func phrase(_ b: Int) -> Phrase {
            let v = Instrument.vocalM
            let ts = [Trajectory(id: 12, pitches: [], durTot: 0.6, fundID12: 240, instrumentation: v),
                      Trajectory(id: 0, pitches: [p(b)], durTot: 0.9, instrumentation: v, vowel: "a"),
                      Trajectory(id: 2, pitches: [p(b), p(b + 2)], durTot: 0.4, instrumentation: v, vowel: "a"),
                      Trajectory(id: 0, pitches: [p(b + 2)], durTot: 1, instrumentation: v, vowel: "a"),
                      Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240, instrumentation: v),
                      Trajectory(id: 0, pitches: [p(b + 1)], durTot: 1, instrumentation: v, vowel: "i", endConsonant: "ma"),
                      Trajectory(id: 1, pitches: [p(b + 1), p(b)], durTot: 0.6, instrumentation: v, vowel: "i")]
            return Phrase(trajectories: ts, raga: EditFixtures.raga, instrumentation: ["Vocal (M)"])
        }
        return Piece(phrases: [phrase(0), phrase(1), phrase(2)], raga: EditFixtures.raga, instrumentation: [.vocalM])
    }

    static func longVocal(minutes: Double) -> Piece {
        var seed: UInt64 = 0x1d7a9
        func rand() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        func pick<T>(_ xs: [T]) -> T { xs[min(Int(rand() * Double(xs.count)), xs.count - 1)] }
        let v = Instrument.vocalM
        let vowels = ["a", "ā", "i", "e", "o", "u"], consonants = ["ma", "na", "ra", "ka", "ga"]
        var phrases: [Phrase] = []
        var total = 0.0
        var swara = 0
        while total < minutes * 60 {
            var ts: [Trajectory] = [Trajectory(id: 12, pitches: [], durTot: 0.3 + rand() * 0.6, fundID12: 240, instrumentation: v)]
            let length = 4 + rand() * 4
            var t = ts[0].durTot
            while t < length {
                let step = pick([-2, -1, -1, 0, 1, 1, 2])
                let next = min(max(swara + step, -5), 11)
                let dur = 0.15 + rand() * 0.45
                let vowel = pick(vowels)
                let traj: Trajectory
                switch rand() {
                case ..<0.40: traj = Trajectory(id: 1, pitches: [p(swara), p(next)], durTot: dur, instrumentation: v, vowel: vowel)
                case ..<0.65: traj = Trajectory(id: 0, pitches: [p(next)], durTot: dur, instrumentation: v, vowel: vowel)
                case ..<0.75: traj = Trajectory(id: 13, pitches: [p(next)], durTot: dur + 0.4, instrumentation: v, vowel: vowel)
                case ..<0.85:
                    let a = min(max(next + pick([-1, 1]), -5), 11)
                    traj = Trajectory(id: 6, pitches: [p(swara), p(next), p(a), p(next)], durTot: dur + 0.3,
                                      durArray: [0.3, 0.4, 0.3], instrumentation: v, vowel: vowel)
                case ..<0.93: traj = Trajectory(id: 2, pitches: [p(swara), p(next)], durTot: dur, instrumentation: v, vowel: vowel,
                                                endConsonant: rand() < 0.3 ? pick(consonants) : nil)
                default: traj = Trajectory(id: 12, pitches: [], durTot: dur * 0.6, fundID12: 240, instrumentation: v)
                }
                ts.append(traj)
                t += traj.durTot
                if traj.id != 12 { swara = next }
            }
            phrases.append(Phrase(trajectories: ts, raga: EditFixtures.raga, instrumentation: ["Vocal (M)"]))
            total += t
        }
        return Piece(phrases: phrases, raga: EditFixtures.raga, instrumentation: [.vocalM])
    }
}
