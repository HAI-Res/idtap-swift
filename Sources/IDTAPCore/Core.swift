// IDTAPCore — STUB. The IDTAPCore worker replaces this with the model port.
//
// Public surface the app integrates against (see docs/briefs/core.md):
//   Piece.fromJSON(data) / piece.toJSON()
//   Pitch, Trajectory, Phrase, Raga, Meter, Group, Section, Assemblage, Automation, Articulation
//   ScoreBuilder.build(piece) -> Score
//   DisplayModel.build(piece) -> DisplayPiece   (added at integration; Canvas owns DisplayPiece)

import Foundation
import IDTAPScore

public enum IDTAPCore {
    public static let version = "0.0.0-stub"
}
