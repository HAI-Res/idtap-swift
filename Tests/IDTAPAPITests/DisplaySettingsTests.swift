import XCTest
@testable import IDTAPAPI

/// Saved display presets. The mock server keeps real state for `users.savedSettings` and
/// `users.defaultSettingsID`, so these are round trips rather than one-call stubs.
final class DisplaySettingsTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!

    /// A preset in the shape of shared/types.ts DisplaySettings, trimmed to the fields the
    /// summary reads plus enough of the rest to prove the raw JSON survives untouched.
    static func preset(id: String, title: String) -> String {
        """
        {
          "title": "\(title)",
          "uniqueId": "\(id)",
          "colors": { "background": "#000000", "axes": "#ffffff", "melograph": "#00ff00",
                      "sargamLines": "#333333", "meter": "#ff0000", "selectedMeter": "#ffaa00",
                      "playhead": "#ffffff" },
          "instruments": [
            { "display": true, "sonify": true, "trajColor": "#ffffff", "selectedTrajColor": "#ff0000" },
            { "display": true, "sonify": false, "trajColor": "#00ffff", "selectedTrajColor": "#ff00ff" }
          ],
          "spectrogram": { "colorMap": "Magma", "intensity": 0.72 },
          "pitchRange": { "max": { "swara": 4, "raised": true, "oct": 1 },
                          "min": { "swara": 0, "raised": true, "oct": -1 } },
          "zoomXFactor": 1.5,
          "zoomYFactor": 2.25,
          "playheadAnimationStyle": "Block",
          "highlightTrajs": true,
          "scaleSystem": "Sargam",
          "timingDisplay": "Real Time",
          "visibility": { "spectrogram": true, "melograph": false, "sargam": true,
                          "sargamLines": true, "bols": false, "transcription": true,
                          "meter": true, "phonemes": false, "phraseDivs": true,
                          "phraseLabels": true, "vibhagLabels": false }
        }
        """
    }

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-settings-tests/\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testSavesAndListsPresets() async throws {
        let client = makeClient()
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-a", title: "Dark").utf8))
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-b", title: "Light").utf8))

        let list = try await client.savedDisplaySettings()
        XCTAssertEqual(list.map(\.id), ["preset-a", "preset-b"])
        XCTAssertEqual(list[0].title, "Dark")
        XCTAssertEqual(list[0].playheadAnimationStyle, "Block")
        XCTAssertEqual(list[0].scaleSystem, "Sargam")
        XCTAssertEqual(list[0].timingDisplay, "Real Time")
        XCTAssertEqual(list[0].colorMap, "Magma")
        XCTAssertEqual(list[0].spectrogramIntensity ?? 0, 0.72, accuracy: 1e-9)
        XCTAssertEqual(list[0].zoomXFactor ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertEqual(list[0].zoomYFactor ?? 0, 2.25, accuracy: 1e-9)
        XCTAssertTrue(list[0].highlightTrajs)
        XCTAssertEqual(list[0].instrumentCount, 2, "the app's tracks have to line up with these")
    }

    func testTheRawDocumentIsHandedBackUntouched() async throws {
        let client = makeClient()
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-a", title: "Dark").utf8))

        // The summary is a convenience; the display panel needs the whole object, including
        // the fields this package deliberately does not model.
        let raw = try await client.savedDisplaySettingsJSON()
        let array = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        XCTAssertEqual(array.count, 1)
        let visibility = try XCTUnwrap(array[0]["visibility"] as? [String: Any])
        XCTAssertEqual(visibility["phraseLabels"] as? Bool, true)
        let range = try XCTUnwrap(array[0]["pitchRange"] as? [String: Any])
        XCTAssertNotNil(range["max"])
        XCTAssertEqual((array[0]["colors"] as? [String: Any])?["playhead"] as? String, "#ffffff")
    }

    func testSaveSendsBothHeadersAndWrapsTheBody() async throws {
        let client = makeClient()
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-a", title: "Dark").utf8))
        let req = server.requests(path: "/saveDisplaySettings")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader, "a mutation: 403 without it")
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        // the server reads req.body.settings, not the bare object
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertNotNil(body["settings"])
        XCTAssertEqual((body["settings"] as? [String: Any])?["uniqueId"] as? String, "preset-a")
    }

    func testUpdateReplacesByUniqueID() async throws {
        let client = makeClient()
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-a", title: "Dark").utf8))
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-b", title: "Light").utf8))

        try await client.updateDisplaySettings(uniqueId: "preset-a",
                                               settingsJSON: Data(Self.preset(id: "preset-a", title: "Darker").utf8))
        let list = try await client.savedDisplaySettings()
        XCTAssertEqual(list.map(\.title), ["Darker", "Light"], "only the named preset changes")

        let req = server.requests(path: "/updateDisplaySettings")[0]
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(body["uniqueId"] as? String, "preset-a")
        XCTAssertNotNil(body["settings"])
    }

    func testUpdatingAPresetThatIsNotThereIs404() async throws {
        let client = makeClient()
        do {
            try await client.updateDisplaySettings(uniqueId: "nope",
                                                   settingsJSON: Data(Self.preset(id: "nope", title: "x").utf8))
            XCTFail("expected 404 — the server matches on the id, it does not create")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    func testDefaultSettingsRoundTripAndMarksTheListedPreset() async throws {
        let client = makeClient()
        // never set: the server's own hard-coded fallback
        let initial = try await client.defaultDisplaySettingsID()
        XCTAssertEqual(initial, DisplaySettings.builtInDefaultID)

        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-a", title: "Dark").utf8))
        try await client.saveDisplaySettings(Data(Self.preset(id: "preset-b", title: "Light").utf8))
        try await client.setDefaultDisplaySettingsID("preset-b")

        let chosen = try await client.defaultDisplaySettingsID()
        XCTAssertEqual(chosen, "preset-b")
        let list = try await client.savedDisplaySettings()
        XCTAssertEqual(list.filter(\.isDefault).map(\.id), ["preset-b"])

        let req = server.requests(path: "/setDefaultSettings")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(body["settingsID"] as? String, "preset-b")
    }

    func testSignedOutGetsAnEmptyListAndTheBuiltInDefault() async throws {
        store.setToken(nil, for: server.baseURL.absoluteString)
        let client = makeClient()
        // /getSavedSettings answers [] rather than 401 (server.ts:2190)
        let list = try await client.savedDisplaySettings()
        XCTAssertEqual(list.count, 0)
        let fallback = try await client.defaultDisplaySettingsID()
        XCTAssertEqual(fallback, DisplaySettings.builtInDefaultID)
    }

    func testAPresetMissingOptionalFieldsStillLists() async throws {
        // presets written by older builds, before scaleSystem/timingDisplay/visibility existed
        server.savedSettings = [["uniqueId": "old", "zoomXFactor": 1.0]]
        let list = try await makeClient().savedDisplaySettings()
        XCTAssertEqual(list.count, 1)

        XCTAssertEqual(list[0].title, "Untitled")
        XCTAssertNil(list[0].scaleSystem)
        XCTAssertNil(list[0].colorMap)
        XCTAssertFalse(list[0].highlightTrajs)
        XCTAssertEqual(list[0].instrumentCount, 0)
    }

    func testAnInvalidPayloadFailsHereNotAtTheServer() async {
        let client = makeClient()
        do {
            try await client.saveDisplaySettings(Data("not json".utf8))
            XCTFail("expected a decoding error")
        } catch IDTAPAPIError.decoding {
            XCTAssertTrue(server.requests(path: "/saveDisplaySettings").isEmpty,
                          "nothing should have gone over the wire")
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }
}
