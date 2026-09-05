import XCTest
@testable import IDTAPCore

final class JSONValueTests: XCTestCase {

    // The articulation keys the model derives from durArrays are produced in TS by using a
    // Double as an object key, so these must agree with `String(n)` in JavaScript exactly.
    func testJSNumberStringMatchesJavaScript() {
        XCTAssertEqual(jsNumberString(0), "0")
        XCTAssertEqual(jsNumberString(-0.0), "0")
        XCTAssertEqual(jsNumberString(1), "1")
        XCTAssertEqual(jsNumberString(-1), "-1")
        XCTAssertEqual(jsNumberString(12), "12")
        XCTAssertEqual(jsNumberString(0.5), "0.5")
        XCTAssertEqual(jsNumberString(0.25), "0.25")
        XCTAssertEqual(jsNumberString(0.2), "0.2")
        XCTAssertEqual(jsNumberString(1.0 / 3.0), "0.3333333333333333")
        XCTAssertEqual(jsNumberString(2.0 / 3.0), "0.6666666666666666")
        XCTAssertEqual(jsNumberString(1.0 / 6.0), "0.16666666666666666")
        XCTAssertEqual(jsNumberString(5.0 / 6.0), "0.8333333333333334")
        XCTAssertEqual(jsNumberString(261.63), "261.63")
        XCTAssertEqual(jsNumberString(1.0594630943592953), "1.0594630943592953")
        XCTAssertEqual(jsNumberString(0.000001), "0.000001")
        XCTAssertEqual(jsNumberString(0.0000001), "1e-7")
        XCTAssertEqual(jsNumberString(1e21), "1e+21")
        XCTAssertEqual(jsNumberString(1e20), "100000000000000000000")
        XCTAssertEqual(jsNumberString(1.5e-8), "1.5e-8")
        XCTAssertEqual(jsNumberString(123456789012345680000), "123456789012345680000")
    }

    func testIntegersEncodeWithoutADecimalPoint() {
        let v: JSONValue = ["durTot": .number(1), "slope": .number(2), "logOffset": .number(0)]
        XCTAssertEqual(v.serialized(), #"{"durTot":1,"logOffset":0,"slope":2}"#)
    }

    func testRoundTripThroughParse() throws {
        let text = #"{"a":[1,2.5,true,null,"x"],"b":{"c":-3}}"#
        let parsed = try JSONValue.parse(text)
        XCTAssertEqual(parsed["a"]?.arrayValue?.count, 5)
        XCTAssertEqual(parsed["b"]?["c"]?.doubleValue, -3)
        XCTAssertEqual(try JSONValue.parse(parsed.serialized()), parsed)
    }

    func testBoolIsNotConfusedWithNumber() throws {
        let parsed = try JSONValue.parse(#"{"t":true,"one":1}"#)
        XCTAssertEqual(parsed["t"], .bool(true))
        XCTAssertEqual(parsed["one"], .number(1))
    }

    func testNullReadsAsMissing() throws {
        let parsed = try JSONValue.parse(#"{"durArray":null}"#)
        XCTAssertNil(parsed["durArray"])
    }

    func testDatesAcceptISOAndLegacyMongo() throws {
        let iso = WireDate.parse(.string("2024-03-04T05:06:07.008Z"))
        XCTAssertNotNil(iso)
        XCTAssertEqual(WireDate.string(iso!), "2024-03-04T05:06:07.008Z")

        let legacy = WireDate.parse(try JSONValue.parse(#"{"$date":"2024-03-04T05:06:07.008Z"}"#))
        XCTAssertEqual(legacy, iso)

        let epoch = WireDate.parse(.object(["$date": .number(1709528767008)]))
        XCTAssertEqual(epoch, iso)

        let noZone = WireDate.parse(.string("2024-03-04T05:06:07"))
        XCTAssertNotNil(noZone)
        XCTAssertEqual(WireDate.string(noZone!), "2024-03-04T05:06:07.000Z")
    }

    func testObjectIDAcceptsBothSpellings() throws {
        XCTAssertEqual(WireObjectID.parse(.string("abc")), "abc")
        XCTAssertEqual(WireObjectID.parse(.object(["$oid": .string("deadbeef")])), "deadbeef")
    }

    func testArrayHelpers() {
        XCTAssertEqual(getStarts([0.2, 0.8]), [0, 0.2])
        XCTAssertEqual(getEnds([0.2, 0.8]), [0.2, 1.0])
        XCTAssertEqual(findLastIndex([0.0, 0.25, 0.5], where: { 0.4 >= $0 }), 1)
        XCTAssertEqual(findLastIndex([0.0, 0.25, 0.5], where: { -1 >= $0 }), -1)
        XCTAssertEqual(linSpace(0, 1, 3), [0, 0.5, 1])
    }

    func testScannerHandlesEscapesNumbersAndErrors() throws {
        let text = #"{"s":"a\"b\\c\/d\n\u00e9\ud83c\udfb5","n":[-0,1e3,2.5E-2,12345678901234567890,0.1],"t":true,"f":false,"z":null,"e":{},"ea":[]}"#
        let v = try JSONValue.parse(text)
        XCTAssertEqual(v["s"]?.stringValue, "a\"b\\c/d\né🎵")
        XCTAssertEqual(v["n"]?.arrayValue?.compactMap(\.doubleValue), [-0.0, 1000, 0.025, 12345678901234567890, 0.1])
        XCTAssertEqual(v["t"]?.boolValue, true)
        XCTAssertEqual(v["f"]?.boolValue, false)
        XCTAssertEqual(v.objectValue?["z"], .null, "subscript hides null; the object keeps it")
        XCTAssertEqual(v["e"], .object([:]))
        XCTAssertEqual(v["ea"], .array([]))
        XCTAssertEqual(try JSONValue.parse(" 42 "), .number(42))
        XCTAssertEqual(try JSONValue.parse("\"x\""), .string("x"))
        for bad in ["{", "[1,", "{\"a\" 1}", "tru", "\"abc", "1 2", "{\"a\":1,}", "[1,]", "\"\\q\""] {
            XCTAssertThrowsError(try JSONValue.parse(bad), bad)
        }
        // The scanner agrees with Foundation on every contract fixture's bytes.
        if Contract.isPresent {
            for entity in ["piece", "phrase", "trajectory", "raga", "meter"] {
                let dir = Contract.directory.appendingPathComponent("fixtures/\(entity)")
                for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".json") {
                    let data = try Data(contentsOf: dir.appendingPathComponent(name))
                    let a = try JSONValue.parse(data)
                    let b = try JSONValue(any: JSONSerialization.jsonObject(with: data))
                    XCTAssertEqual(a, b, name)
                }
            }
        }
    }
}
