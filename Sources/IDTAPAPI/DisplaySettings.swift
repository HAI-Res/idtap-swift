// Saved display settings: the per-user presets the editor's display panel writes.
//
// The document lives on the user record (`users.savedSettings`, an array) with one entry
// per preset, keyed by `uniqueId`, plus `defaultSettingsID` naming which one loads first.
// Shape: idtap-platform/shared/types.ts DisplaySettings.
//
// Raw `Data` in and out, for the same reason the transcription documents are raw: the web
// app owns that shape, it is large and still moving, and a second decoder here would be a
// second thing to drift. The typed summary carries only what a picker needs to draw a row.

import Foundation

/// Enough of a preset to list it. Everything else stays in the raw JSON.
public struct DisplaySettingsSummary: Codable, Sendable, Identifiable, Equatable {
    /// `uniqueId` on the wire.
    public var id: String
    public var title: String
    public var playheadAnimationStyle: String?
    public var scaleSystem: String?
    public var timingDisplay: String?
    public var colorMap: String?
    public var spectrogramIntensity: Double?
    public var zoomXFactor: Double?
    public var zoomYFactor: Double?
    public var highlightTrajs: Bool
    /// How many instruments the preset carries colours for — the app's tracks must line up.
    public var instrumentCount: Int
    /// True when this is the user's `defaultSettingsID`. Filled in by the client, not the server.
    public var isDefault: Bool

    public init(id: String, title: String, playheadAnimationStyle: String? = nil,
                scaleSystem: String? = nil, timingDisplay: String? = nil, colorMap: String? = nil,
                spectrogramIntensity: Double? = nil, zoomXFactor: Double? = nil,
                zoomYFactor: Double? = nil, highlightTrajs: Bool = false,
                instrumentCount: Int = 0, isDefault: Bool = false) {
        self.id = id; self.title = title; self.playheadAnimationStyle = playheadAnimationStyle
        self.scaleSystem = scaleSystem; self.timingDisplay = timingDisplay; self.colorMap = colorMap
        self.spectrogramIntensity = spectrogramIntensity; self.zoomXFactor = zoomXFactor
        self.zoomYFactor = zoomYFactor; self.highlightTrajs = highlightTrajs
        self.instrumentCount = instrumentCount; self.isDefault = isDefault
    }
}

/// One entry of `users.savedSettings`, decoded only as far as the summary needs.
struct DisplaySettingsDocument: Decodable {
    var uniqueId: String
    var title: String?
    var playheadAnimationStyle: String?
    var scaleSystem: String?
    var timingDisplay: String?
    var highlightTrajs: Bool?
    var zoomXFactor: Double?
    var zoomYFactor: Double?
    var spectrogram: Spectrogram?
    var instruments: [Instrument]?

    struct Spectrogram: Decodable { var colorMap: String?; var intensity: Double? }
    struct Instrument: Decodable { var display: Bool?; var sonify: Bool? }

    func summary(defaultID: String?) -> DisplaySettingsSummary {
        DisplaySettingsSummary(
            id: uniqueId,
            title: (title?.isEmpty == false ? title! : "Untitled"),
            playheadAnimationStyle: playheadAnimationStyle,
            scaleSystem: scaleSystem,
            timingDisplay: timingDisplay,
            colorMap: spectrogram?.colorMap,
            spectrogramIntensity: spectrogram?.intensity,
            zoomXFactor: zoomXFactor,
            zoomYFactor: zoomYFactor,
            highlightTrajs: highlightTrajs ?? false,
            instrumentCount: instruments?.count ?? 0,
            isDefault: defaultID != nil && defaultID == uniqueId
        )
    }
}

public enum DisplaySettings {
    /// What `/getDefaultSettings` answers when the user has never chosen one — and when
    /// nobody is signed in (server.ts:2246-2258). Hard-coded on the server, so hard-coded
    /// here; the app needs a preset id before the first request completes.
    public static let builtInDefaultID = "ffa38001-f592-4778-a91e-c4ef5c99b081"
}

extension IDTAPClient {
    /// Raw `users.savedSettings` array. `[]` when signed out — the route does not 401.
    public func savedDisplaySettingsJSON() async throws -> Data {
        try await transport.get("/getSavedSettings")
    }

    /// The saved presets, with `isDefault` resolved against `/getDefaultSettings`.
    public func savedDisplaySettings() async throws -> [DisplaySettingsSummary] {
        let data = try await savedDisplaySettingsJSON()
        let docs = try IDTAPJSON.decoder().decode([DisplaySettingsDocument].self, from: data)
        // One extra request, but a picker that cannot show which row is the default is not
        // much of a picker. A failure here only costs the highlight.
        let defaultID = try? await defaultDisplaySettingsID()
        return docs.map { $0.summary(defaultID: defaultID) }
    }

    /// Append a preset. `settingsJSON` is one DisplaySettings object; the server wraps it
    /// into `users.savedSettings` itself.
    @discardableResult
    public func saveDisplaySettings(_ settingsJSON: Data) async throws -> Data {
        try await transport.postJSON("/saveDisplaySettings",
                                     body: try IDTAPClient.wrap(settingsJSON, as: "settings"))
    }

    /// Replace the preset whose `uniqueId` is `uniqueId`. 404 when the user has no such
    /// preset — the server matches on the id, it does not create one.
    @discardableResult
    public func updateDisplaySettings(uniqueId: String, settingsJSON: Data) async throws -> Data {
        try await transport.postJSON("/updateDisplaySettings",
                                     body: try IDTAPClient.wrap(settingsJSON, as: "settings",
                                                                extra: ["uniqueId": uniqueId]))
    }

    /// The user's `defaultSettingsID`, or the built-in one when they have never set it.
    public func defaultDisplaySettingsID() async throws -> String {
        let data = try await transport.get("/getDefaultSettings")
        // `res.json('…')` — a bare JSON string, not an object.
        guard let id = try? JSONDecoder().decode(String.self, from: data) else {
            throw IDTAPAPIError.decoding("/getDefaultSettings did not return a string")
        }
        return id
    }

    @discardableResult
    public func setDefaultDisplaySettingsID(_ settingsID: String) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["settingsID": settingsID])
        return try await transport.postJSON("/setDefaultSettings", body: body)
    }

    /// `{ "<key>": <the caller's raw JSON>, …extra }`. Parsing rather than splicing strings
    /// so an invalid body fails here instead of confusing the server.
    static func wrap(_ json: Data, as key: String, extra: [String: Any] = [:]) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: json) else {
            throw IDTAPAPIError.decoding("settings payload is not JSON")
        }
        var body: [String: Any] = extra
        body[key] = object
        return try JSONSerialization.data(withJSONObject: body)
    }
}
