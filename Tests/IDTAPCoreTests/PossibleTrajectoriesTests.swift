import XCTest
@testable import IDTAPCore

/// piece.ts `possibleTrajs`, with the web's tile index 12 read as id 13 (id 12 is silence).
final class PossibleTrajectoriesTests: XCTestCase {
    func testShapesOfferedPerInstrument() {
        XCTAssertEqual(Instrument.vocalF.possibleTrajectoryIDs, [0, 1, 2, 3, 4, 5, 6, 13])
        XCTAssertEqual(Instrument.sarangi.possibleTrajectoryIDs, [0, 1, 2, 3, 4, 5, 6, 13])
        XCTAssertEqual(Instrument.harmonium.possibleTrajectoryIDs, [0, 13])
        XCTAssertEqual(Instrument.sitar.possibleTrajectoryIDs, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13])
        for inst in Instrument.allCases {
            XCTAssertFalse(inst.possibleTrajectoryIDs.contains(12), "\(inst) offers silence as a shape")
        }
    }
}
