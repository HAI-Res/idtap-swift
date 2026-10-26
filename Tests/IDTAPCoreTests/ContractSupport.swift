import XCTest
import Foundation
@testable import IDTAPCore

/// Loads the golden fixtures from the sibling `idtap-contract` checkout.
///
/// The contract lives outside this repo (`IDTAP_CONTRACT_DIR` overrides the default location).
/// When it is absent every conformance test skips with a message — except when
/// `REQUIRE_CONTRACT=1`, which turns a missing checkout into a hard failure. That mirrors the TS
/// adapter in `idtap-platform/src/ts/tests/contract-conformance.test.ts`.
enum Contract {
    static let directory: URL = {
        if let override = ProcessInfo.processInfo.environment["IDTAP_CONTRACT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Documents/2026/MIT/projects/idtap/idtap-contract")
    }()

    static let isPresent: Bool = {
        var isDir: ObjCBool = false
        let fixtures = directory.appendingPathComponent("fixtures").path
        return FileManager.default.fileExists(atPath: fixtures, isDirectory: &isDir) && isDir.boolValue
    }()

    static let isRequired = ProcessInfo.processInfo.environment["REQUIRE_CONTRACT"] == "1"

    struct Fixture {
        let name: String
        let json: JSONValue

        var expected: JSONValue { json["expected"] ?? .object([:]) }
        var context: JSONValue { json["context"] ?? .object([:]) }
        var tolerance: Double { json["tolerance"]?["rel"]?.doubleValue ?? 1e-9 }

        var contextRatios: Ratios? {
            context["ratios"]?.arrayValue.map { $0.map(RatioEntry.from) }
        }
        var contextFundamental: Double? { context["fundamental"]?.doubleValue }
    }

    static func fixtures(_ entity: String) throws -> [Fixture] {
        guard isPresent else { return [] }
        let dir = directory.appendingPathComponent("fixtures/\(entity)")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") && $0 != "index.json" }
            .sorted()
        return try names.map { name in
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            return Fixture(name: name, json: try JSONValue.parse(data))
        }
    }

    /// Skips (or fails, under REQUIRE_CONTRACT=1) when the checkout is missing. Returns false
    /// when the caller should stop.
    static func requireFixtures(_ test: XCTestCase, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if isPresent { return true }
        if isRequired {
            XCTFail("REQUIRE_CONTRACT=1 but no idtap-contract fixtures at \(directory.path)",
                    file: file, line: line)
        } else {
            print("skipping contract conformance: no fixtures at \(directory.path) " +
                  "(set IDTAP_CONTRACT_DIR, or REQUIRE_CONTRACT=1 to make this fail)")
        }
        return false
    }
}

/// The contract's comparison rule: relative to the larger magnitude, with a floor so zeros work.
func assertRelativelyEqual(_ got: Double, _ want: Double, _ rel: Double, _ message: @autoclosure () -> String,
                           file: StaticString = #filePath, line: UInt = #line) {
    let scale = max(abs(got), abs(want), 1e-12)
    XCTAssertLessThanOrEqual(abs(got - want), rel * scale,
                             "\(message()): got \(got), want \(want)", file: file, line: line)
}

func assertRelativelyEqual(_ got: [Double], _ want: [Double], _ rel: Double, _ message: @autoclosure () -> String,
                           file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(got.count, want.count, "\(message()): count", file: file, line: line)
    for (i, (g, w)) in zip(got, want).enumerated() {
        assertRelativelyEqual(g, w, rel, "\(message())[\(i)]", file: file, line: line)
    }
}

/// Flattens a fixture's nested `[number | number[]]` into reading order, as the TS adapter does.
func flattenNumbers(_ value: JSONValue?) -> [Double] {
    guard let arr = value?.arrayValue else { return [] }
    return arr.flatMap { entry -> [Double] in
        if let sub = entry.arrayValue { return sub.compactMap(\.doubleValue) }
        return [entry.doubleValue ?? 0]
    }
}
