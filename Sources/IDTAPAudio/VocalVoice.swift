import Foundation

/// The vocal (Klatt) voice of a track: the four render parameters of a voice preset from the
/// two-pass Klatt predictor (HAI-Res/autotranscribe-synth-loss, `atsl.preset.Voice`).
/// `.neutral` is IDTAP's default voice; a preset moves it toward a singer on a recording.
public struct VocalVoice: Equatable, Codable, Sendable {
    /// Glottal open phase, 0–1 (0.7 neutral).
    public var openPhase: Double
    /// Spectral tilt of the source in dB at 3 kHz; higher is darker (0 neutral, off).
    public var tiltDb: Double
    /// Multiplies F1–F6, the vocal-tract length (1 neutral).
    public var tractScale: Double
    /// Multiplies B1–B3, the formant bandwidths (1 neutral).
    public var bandwidthScale: Double

    public init(openPhase: Double = 0.7, tiltDb: Double = 0, tractScale: Double = 1, bandwidthScale: Double = 1) {
        self.openPhase = openPhase; self.tiltDb = tiltDb; self.tractScale = tractScale; self.bandwidthScale = bandwidthScale
    }

    public static let neutral = VocalVoice()

    /// Which preset fields to use (atsl `load_voice(trust:)`): `.recording` uses all four, right
    /// for playing against the recording the preset was made from; `.voice` keeps only open
    /// phase and bandwidth scale, the fields that describe the singer, for other material.
    public enum Trust: String, Codable, Sendable { case recording, voice }

    /// The voice in an atsl preset JSON (`scripts/singer_preset.py`): its `render` block.
    public static func fromPreset(_ data: Data, trust: Trust = .recording) throws -> VocalVoice {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let r = obj["render"] as? [String: Any],
              let oq = (r["open_phase_ratio"] as? NSNumber)?.doubleValue,
              let tilt = (r["tilt_db"] as? NSNumber)?.doubleValue,
              let tract = (r["tract_scale"] as? NSNumber)?.doubleValue,
              let b = (r["b_scale"] as? NSNumber)?.doubleValue else {
            throw CocoaError(.fileReadCorruptFile)
        }
        switch trust {
        case .recording: return VocalVoice(openPhase: oq, tiltDb: tilt, tractScale: tract, bandwidthScale: b)
        case .voice: return VocalVoice(openPhase: oq, bandwidthScale: b)
        }
    }
}
