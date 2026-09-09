import CoreGraphics
import XCTest
@testable import IDTAPCanvas

/// The marker glyphs are geometry copied from TranscriptionLayer.vue, so the tests check
/// geometry: draw one marker on a white bitmap and ask where the ink landed relative to the
/// note. That catches a sign error or a missing font (tofu still leaves ink, so the phoneme
/// tests also check the ink is the right size).
final class MarkerRenderingTests: XCTestCase {

    private let size = 240
    private let viewport = Viewport(timeStart: 0, timeEnd: 10, logFreqMin: 7, logFreqMax: 9)
    private var rect: CGRect { CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size)) }
    /// The note every marker in these tests sits on: the middle of the bitmap.
    private let noteTime = 5.0, noteLogFreq = 8.0

    /// Bounding box of non-white pixels in the renderer's top-left-origin coordinates. A
    /// CGBitmapContext's first memory row is the top of the *user-space* image, and the renderer
    /// flips into user space itself, so a memory row has to be flipped back here.
    private func inkBounds(_ markers: [DisplayMarker], style: CanvasStyle = CanvasStyle(),
                           options: DisplayOptions = DisplayOptions()) -> CGRect? {
        let ctx = makeBitmapContext(width: size, height: size)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        var renderer = TimelineRenderer(style: style, options: options, flipped: false)
        renderer.options.spectrogram = false
        let piece = DisplayPiece(duration: 10, trajectories: [], sargamLines: [], markers: markers)
        renderer.drawMarkers(in: ctx, rect: rect, viewport: viewport, cache: DisplayCache(piece: piece))
        guard let data = ctx.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var minX = size, minY = size, maxX = -1, maxY = -1
        for row in 0..<size {
            for col in 0..<size {
                let i = (row * size + col) * 4
                if bytes[i] < 240 || bytes[i + 1] < 240 || bytes[i + 2] < 240 {
                    minX = min(minX, col); maxX = max(maxX, col)
                    minY = min(minY, row); maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: size - maxY - 1, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private var notePoint: CGPoint {
        CGPoint(x: viewport.x(forTime: noteTime, in: rect), y: viewport.y(forLogFreq: noteLogFreq, in: rect))
    }

    // MARK: - Labels

    func testSargamLabelUsesTheWebsSixPlacements() throws {
        // renderSargam: 0 below, 1 above, 2 above-left, 3 below-left, 4 above-right, 5 below-right.
        let expectations: [(Int, CGFloat, CGFloat)] = [   // (position, dx sign, dy sign)
            (0, 0, 1), (1, 0, -1), (2, -1, -1), (3, -1, 1), (4, 1, -1), (5, 1, 1),
        ]
        for (position, dx, dy) in expectations {
            let marker = DisplayMarker(kind: .sargamLabel, time: noteTime, logFreq: noteLogFreq,
                                       text: "S", layer: 0, position: position)
            let ink = try XCTUnwrap(inkBounds([marker]), "position \(position) drew nothing")
            let centre = CGPoint(x: ink.midX, y: ink.midY)
            XCTAssertEqual((centre.y - notePoint.y).sign == .minus ? -1 : 1, dy,
                           "position \(position) is on the wrong side vertically")
            if dx != 0 {
                XCTAssertEqual((centre.x - notePoint.x).sign == .minus ? -1 : 1, dx,
                               "position \(position) is on the wrong side horizontally")
            }
            // 15 pt above or below, centred on the glyph box.
            XCTAssertEqual(abs(centre.y - notePoint.y), 15, accuracy: 6, "position \(position)")
        }
    }

    func testSargamLabelWithoutAPositionStillDraws() throws {
        let marker = DisplayMarker(kind: .sargamLabel, time: noteTime, logFreq: noteLogFreq, text: "P")
        let ink = try XCTUnwrap(inkBounds([marker]))
        XCTAssertGreaterThan(ink.width, 3)
    }

    func testBolAndPhonemesSitAboveTheNote() throws {
        for (kind, text) in [(DisplayMarker.Kind.bol, "dha"), (.vowel, "a"), (.consonant, "k")] {
            let marker = DisplayMarker(kind: kind, time: noteTime, logFreq: noteLogFreq, text: text)
            // A consonant also draws its diamond on the note; measure the label alone.
            var opts = DisplayOptions()
            opts.glyphMarkers = false
            let ink = try XCTUnwrap(inkBounds([marker], options: opts), "\(kind) drew nothing")
            XCTAssertLessThan(ink.midY, notePoint.y, "\(kind) should sit above the curve")
            XCTAssertEqual(abs(ink.midY - notePoint.y), 14.5, accuracy: 6, "\(kind)")
        }
    }

    func testDevanagariAndIPARenderRatherThanTofu() throws {
        // If CoreText had no fallback for these scripts the glyphs would be missing-glyph boxes,
        // which are narrower and squarer than the real text; compare against Latin of the same
        // length instead of asserting an absolute size.
        let latin = try XCTUnwrap(inkBounds([DisplayMarker(kind: .vowel, time: noteTime,
                                                           logFreq: noteLogFreq, text: "aa")]))
        for text in ["आ", "ऋ", "ɑː", "eː"] {
            let ink = try XCTUnwrap(inkBounds([DisplayMarker(kind: .vowel, time: noteTime,
                                                             logFreq: noteLogFreq, text: text)]),
                                    "\(text) drew nothing")
            XCTAssertGreaterThan(ink.width, 4, "\(text) drew almost nothing")
            XCTAssertGreaterThan(ink.height, 4, "\(text) drew almost nothing")
            XCTAssertLessThan(abs(ink.midY - latin.midY), 8, "\(text) sits at a different height")
        }
    }

    func testPhonemesRespectTheVisibilityToggle() {
        var options = DisplayOptions()
        options.phonemes = false
        XCTAssertNil(inkBounds([DisplayMarker(kind: .vowel, time: noteTime, logFreq: noteLogFreq, text: "a")],
                               options: options))
        options.sargamLabels = false
        XCTAssertNil(inkBounds([DisplayMarker(kind: .sargamLabel, time: noteTime, logFreq: noteLogFreq,
                                              text: "S", position: 1)], options: options))
    }

    // MARK: - Glyphs

    func testPluckTriangleSitsJustAfterTheArticulation() throws {
        let ink = try XCTUnwrap(inkBounds([DisplayMarker(kind: .pluck, time: noteTime, logFreq: noteLogFreq)]))
        // renderPlucks offsets the symbol by sqrt(40)/2 in x and centres it in y.
        XCTAssertGreaterThan(ink.midX, notePoint.x)
        XCTAssertLessThan(ink.midX - notePoint.x, 8)
        XCTAssertEqual(ink.midY, notePoint.y, accuracy: 2)
        XCTAssertLessThan(ink.width, 16)
    }

    func testDampenBracketSitsAtTheEndAndSpansSixteenPoints() throws {
        let ink = try XCTUnwrap(inkBounds([DisplayMarker(kind: .dampen, time: noteTime, logFreq: noteLogFreq)]))
        XCTAssertEqual(ink.height, 19, accuracy: 3)      // 16 pt of bracket plus a 3 pt stroke
        XCTAssertLessThanOrEqual(ink.midX, notePoint.x + 1)
        XCTAssertEqual(ink.midY, notePoint.y, accuracy: 1.5)
    }

    func testKrintinArrowsPointUpForHammerOnAndDownForHammerOff() throws {
        let on = try XCTUnwrap(inkBounds([DisplayMarker(kind: .hammerOn, time: noteTime, logFreq: noteLogFreq)]))
        let off = try XCTUnwrap(inkBounds([DisplayMarker(kind: .hammerOff, time: noteTime, logFreq: noteLogFreq)]))
        XCTAssertLessThan(on.minY, notePoint.y - 5, "a hammer-on turns upward")
        XCTAssertGreaterThan(off.maxY, notePoint.y + 5, "a hammer-off turns downward")
        // Both run 10 pt to the left of the note, like the web app's L.
        XCTAssertEqual(on.minX, notePoint.x - 11, accuracy: 2)
        XCTAssertEqual(off.minX, notePoint.x - 11, accuracy: 2)
        // A krintin with no direction takes the hammer-off form.
        let krintin = try XCTUnwrap(inkBounds([DisplayMarker(kind: .krintin, time: noteTime, logFreq: noteLogFreq)]))
        XCTAssertEqual(krintin.midY, off.midY, accuracy: 1)
    }

    func testChikariIsAnX() throws {
        let ink = try XCTUnwrap(inkBounds([DisplayMarker(kind: .chikari, time: noteTime, logFreq: noteLogFreq)]))
        XCTAssertEqual(ink.width, ink.height, accuracy: 2)
        XCTAssertEqual(ink.midX, notePoint.x, accuracy: 1)
        XCTAssertEqual(ink.midY, notePoint.y, accuracy: 1)
        XCTAssertEqual(ink.width, 2 * sqrt(80 - 1.7) * 0.6189 + 3, accuracy: 2, "d3 v7 symbolX extent plus the stroke")
    }

    func testSlideArrowPointsTheWayThePitchGoes() throws {
        let up = try XCTUnwrap(inkBounds([DisplayMarker(kind: .slide, time: noteTime, logFreq: noteLogFreq, text: "up")]))
        let down = try XCTUnwrap(inkBounds([DisplayMarker(kind: .slide, time: noteTime, logFreq: noteLogFreq, text: "down")]))
        // Both are the same 20 pt vertical line through the note; the arrowhead is what differs.
        XCTAssertEqual(up.height, 21, accuracy: 3)
        XCTAssertEqual(up.midX, notePoint.x, accuracy: 1)
        XCTAssertEqual(up.midY, notePoint.y, accuracy: 2)
        XCTAssertEqual(down.midY, notePoint.y, accuracy: 2)
        XCTAssertLessThan(up.width, 9)
        // The head is 6 pt wide: find which end is wide.
        func headIsAtTop(_ text: String) -> Bool {
            let ctx = makeBitmapContext(width: size, height: size)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(rect)
            var r = TimelineRenderer(style: CanvasStyle(), options: DisplayOptions(), flipped: false)
            r.options.spectrogram = false
            let piece = DisplayPiece(duration: 10, trajectories: [], sargamLines: [], markers: [DisplayMarker(kind: .slide, time: noteTime, logFreq: noteLogFreq, text: text)])
            r.drawMarkers(in: ctx, rect: rect, viewport: viewport, cache: DisplayCache(piece: piece))
            let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: size * size * 4)
            func dark(_ x: Int, _ y: Int) -> Bool { let i = ((size - 1 - y) * size + x) * 4; return bytes[i] < 240 }
            let x = Int(notePoint.x.rounded()), y = Int(notePoint.y.rounded())
            return dark(x - 2, y - 8) || dark(x + 2, y - 8)
        }
        XCTAssertTrue(headIsAtTop("up"))
        XCTAssertFalse(headIsAtTop("down"))
    }

    func testConsonantDiamondSitsOnTheNoteWithOptionalLabel() throws {
        let bare = try XCTUnwrap(inkBounds([DisplayMarker(kind: .consonant, time: noteTime, logFreq: noteLogFreq)]))
        // d3.symbolDiamond(40): about 6.8 wide and 11.8 tall, centred on the note.
        XCTAssertEqual(bare.width, 7, accuracy: 2)
        XCTAssertEqual(bare.height, 12, accuracy: 2)
        XCTAssertEqual(bare.midX, notePoint.x, accuracy: 1)
        XCTAssertEqual(bare.midY, notePoint.y, accuracy: 1)
        // With text the label sits above the diamond, so the ink reaches higher.
        let labelled = try XCTUnwrap(inkBounds([DisplayMarker(kind: .consonant, time: noteTime, logFreq: noteLogFreq, text: "t")]))
        XCTAssertLessThan(labelled.minY, bare.minY - 6)
        XCTAssertEqual(labelled.maxY, bare.maxY, accuracy: 1)
    }

    func testMarkersWithoutAPitchDrawNothingAsGlyphs() {
        XCTAssertNil(inkBounds([DisplayMarker(kind: .pluck, time: noteTime)]))
        XCTAssertNil(inkBounds([DisplayMarker(kind: .vowel, time: noteTime, text: "a")]))
    }
}
