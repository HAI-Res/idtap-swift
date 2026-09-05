// Locating and loading the synth-conformance fixtures.
//
// The fixtures are a set of short Scores in JSON under Fixtures/synth. They are the input to two
// renderers: this engine, and the web app's own worklets running in an OfflineAudioContext (see
// scripts/render-web-fixtures in the idtap-platform worktree). The point of a shared input file
// is that neither implementation gets to decide what the score was.

import Foundation
import XCTest
import IDTAPScore

enum SynthFixtures {
    /// Fixtures/synth, found by walking up from this file rather than by a bundle resource, so
    /// the same path works from `swift test`, from Xcode and from a script.
    static var directory: URL {
        var url = URL(fileURLWithPath: #filePath)   // Tests/IDTAPAudioTests/FixtureSupport.swift
            .deletingLastPathComponent()            // Tests/IDTAPAudioTests
            .deletingLastPathComponent()            // Tests
            .deletingLastPathComponent()            // repository root
        url.appendPathComponent("Fixtures", isDirectory: true)
        url.appendPathComponent("synth", isDirectory: true)
        return url
    }

    /// Where the web renderer writes its WAVs. Absent unless someone has run it; the comparison
    /// tests skip rather than fail in that case.
    static var webDirectory: URL { directory.appendingPathComponent("web", isDirectory: true) }

    static func documents() throws -> [ScoreDocument] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
            .sorted()
        return try names.map { try ScoreDocument.load(contentsOf: directory.appendingPathComponent($0)) }
    }

    static func document(named name: String) throws -> ScoreDocument {
        try ScoreDocument.load(contentsOf: directory.appendingPathComponent("\(name).json"))
    }
}
