// IDTAPCore — the IDTAP domain model in Swift.
//
// Public surface the app integrates against (see docs/briefs/core.md and HANDOFF.md):
//   Piece.fromJSON(json, ragaRules:) / piece.toJSON()
//   Pitch, Trajectory, Phrase, Raga, Meter, Group, Chikari, Automation, Articulation
//   ScoreBuilder.build(piece) -> IDTAPScore.Score
//   DisplayDescription.build(piece) -> DisplayDescription   (the integrator maps it to
//                                                            IDTAPCanvas.DisplayPiece)

import Foundation
import IDTAPScore

public enum IDTAPCore {
    public static let version = "0.1.0"
}
