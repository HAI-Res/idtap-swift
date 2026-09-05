import XCTest
@testable import IDTAPAPI

final class GzipTests: XCTestCase {
    func testRoundTrip() throws {
        // shaped like a spectrogram row block: 361 bins × 200 frames of uint8
        var matrix = Data(count: 361 * 200)
        for i in 0..<matrix.count { matrix[i] = UInt8((i &* 31) & 0xff) }
        let gz = try Gzip.deflate(matrix)
        XCTAssertLessThan(gz.count, matrix.count)
        XCTAssertEqual(try Gzip.inflate(gz), matrix)
    }

    func testInflatesGzipProducedByCommandLineGzip() throws {
        // A gzip stream written by `gzip` itself, so we are not just testing zlib against
        // itself: `printf 'idtap' | gzip -n | xxd -p`
        let hex = "1f8b0800000000000003cb4c29492c000023695f9905000000"
        var bytes = [UInt8]()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            bytes.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        XCTAssertEqual(String(data: try Gzip.inflate(Data(bytes)), encoding: .utf8), "idtap")
    }

    func testEmptyInput() throws {
        XCTAssertEqual(try Gzip.inflate(Data()), Data())
        XCTAssertEqual(try Gzip.inflate(try Gzip.deflate(Data())), Data())
    }

    func testCorruptInputThrows() {
        XCTAssertThrowsError(try Gzip.inflate(Data([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe, 0xef])))
        XCTAssertThrowsError(try Gzip.inflate(Data("not gzip at all".utf8)))
    }

    func testLargePayloadCrossesChunkBoundaries() throws {
        var big = Data(count: 3 * (1 << 18) + 17)   // > the 256 KiB inflate chunk
        for i in stride(from: 0, to: big.count, by: 7) { big[i] = UInt8(i & 0xff) }
        XCTAssertEqual(try Gzip.inflate(try Gzip.deflate(big)), big)
    }
}
