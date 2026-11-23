// idtap-render — a piece's synthesised voice as a mono 16-bit WAV, for comparing against the recording.
//   IDTAPRender PIECE.json OUT.wav [--voice PRESET.json] [--from S] [--to S]
import Foundation
import IDTAPAudio
import IDTAPCore

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
let voicePath = option("--voice"), from = Double(option("--from") ?? "") ?? 0, toArg = Double(option("--to") ?? "")
guard args.count == 2 else { FileHandle.standardError.write(Data("usage: IDTAPRender PIECE.json OUT.wav [--voice P.json] [--from S] [--to S]\n".utf8)); exit(2) }
let piece = Piece.fromJSON(try JSONValue.parse(try Data(contentsOf: URL(fileURLWithPath: args[0]))))
let score = ScoreBuilder.build(piece)
let sr = 48_000.0
let engine = try AudioEngine(sampleRate: sr)
if let voicePath { engine.setVoice(track: 0, try VocalVoice.fromPreset(try Data(contentsOf: URL(fileURLWithPath: voicePath)))) }
engine.load(score: score)
let to = min(toArg ?? score.duration, score.duration)
let all = engine.renderOffline(duration: to)
let x = Array(all[Int(from * sr)...])
var wav = Data()
func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
wav.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + x.count * 2)); wav.append(contentsOf: Array("WAVEfmt ".utf8))
le(UInt32(16)); le(UInt16(1)); le(UInt16(1)); le(UInt32(sr)); le(UInt32(sr * 2)); le(UInt16(2)); le(UInt16(16))
wav.append(contentsOf: Array("data".utf8)); le(UInt32(x.count * 2))
for v in x { le(Int16(max(-1, min(1, v)) * 32767)) }
try wav.write(to: URL(fileURLWithPath: args[1]))
print("rendered \(Double(x.count) / sr) s, peak \(x.map { abs($0) }.max() ?? 0)")
