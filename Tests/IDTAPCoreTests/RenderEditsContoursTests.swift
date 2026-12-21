import XCTest
@testable import IDTAPCore

/// Render Edits' contour file against the renderer's own Python export (render_edits.py
/// --dump-contours). The full cases read model · autotune's acceptance files when they are on this
/// Mac (IDTAP_AUTOTUNE_DIR, default ~/6/automatic transcription/runs/autotune) and skip otherwise.
final class RenderEditsContoursTests: XCTestCase {
    func testFramesAndSilence() {
        // Two 0.1 s fixed notes, Sa and Pa, around a 0.05 s silence; Sa 220 Hz.
        let sa = 220.0
        let saP = Pitch(swara: 0, fundamental: sa), paP = Pitch(swara: 4, fundamental: sa)
        let silence = Trajectory(id: 12, pitches: [saP], durTot: 0.05)
        let phrase = Phrase(trajectories: [Trajectory(id: 0, pitches: [saP], durTot: 0.1), silence,
                                           Trajectory(id: 0, pitches: [paP], durTot: 0.1)], durTot: 0.25, startTime: 0)
        let piece = Piece(phrases: [phrase], raga: Raga(fundamental: sa))
        let t = RenderEditsContours.track(piece, track: 0)
        XCTAssertEqual(t.cents.count, 50)
        XCTAssertEqual(t.cents[0], 0)
        XCTAssertNil(t.cents[25])                        // silence: no pitch
        XCTAssertEqual(t.cents[49]!, 1200 * log2(paP.frequency / sa), accuracy: 0.001)
        XCTAssertEqual(t.trajectories.map(\.id), [0, 12, 0])
        XCTAssertEqual(t.trajectories[1].pitchesHz, [])  // not the raga fundamental
        XCTAssertEqual(t.trajectories[2].start, 0.15, accuracy: 1e-9)
    }

    func testMatchesPythonExport() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IDTAP_AUTOTUNE_DIR"]
                      ?? NSString(string: "~/6/automatic transcription/runs/autotune").expandingTildeInPath)
        let orig = dir.appendingPathComponent("snap_v1/piece.json")
        guard FileManager.default.fileExists(atPath: orig.path) else { throw XCTSkip("autotune files not on this Mac") }
        let o = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: orig)))
        for (edited, ref) in [("edit_user_v1/edited_in_app.json", "edit_user_v1/contours_ref.json"),
                              ("edit_demo/edited.json", "edit_demo/contours_ref.json")] {
            let e = Piece.fromJSON(try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent(edited))))
            let mine = try JSONSerialization.jsonObject(with: RenderEditsContours.data(orig: o, edited: e)) as! [String: Any]
            let want = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(ref))) as! [String: Any]
            XCTAssertEqual(mine["tonic_hz"] as! Double, want["tonic_hz"] as! Double, accuracy: 1e-9)
            for side in ["orig", "edited"] {
                let (m, w) = (mine[side] as! [String: Any], want[side] as! [String: Any])
                let report = RenderEditsContoursCompare.compare(m, w)
                XCTAssertTrue(report.ok, "\(edited) \(side): \(report.summary)")
            }
        }
    }
}
