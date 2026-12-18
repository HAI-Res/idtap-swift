import XCTest
import CoreGraphics
@testable import IDTAPCanvas

/// The syllable lane's words must sit centred in their boxes, in the top-left-origin space the
/// timeline draws in (they were top-aligned, 2026-12-18: `.leftMiddle` puts text high).
final class TextCenteringTests: XCTestCase {
    /// Vertical centre of the ink, in top-left coordinates, of `text` drawn on the lane's baseline for y = `mid`.
    func inkCentre(_ text: String, size: CGFloat, mid: CGFloat) -> CGFloat {
        let w = 200, h = 80
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // as the view: top-left origin, flipped text matrix
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let r = TimelineRenderer()
        r.drawText(text, in: ctx, at: CGPoint(x: 10, y: r.laneBaseline(midY: mid, size: size)), size: size,
                   color: CGColor(gray: 1, alpha: 1), anchor: .leftBaseline)
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var rows: [Int] = []
        for row in 0..<h where (0..<w).contains(where: { px[(row * w + $0) * 4 + 3] > 64 }) { rows.append(row) }
        // bitmap memory rows run top to bottom, the same as the flipped space
        return CGFloat(rows.first! + rows.last!) / 2 + 0.5
    }

    func testLaneLowercaseIsCentred() {
        // x-height words ("wer", "ma") are what the syllable lane mostly shows
        XCTAssertEqual(inkCentre("wer ma ne", size: 13, mid: 40), 40, accuracy: 1.5)
    }

    func testLaneMixedCaseIsCentred() {
        XCTAssertEqual(inkCentre("Şerê Uris", size: 13, mid: 40), 40, accuracy: 2.5)
    }
}
