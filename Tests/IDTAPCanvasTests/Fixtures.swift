import CoreGraphics
import Foundation
@testable import IDTAPCanvas

/// A synthetic transcription: `count` trajectories laid end to end across `duration`, each a
/// sine in log2 space sampled at `pointsPer` points, spread over four tracks and two strings,
/// with sargam lines and a marker per trajectory.
func makeSyntheticPiece(count: Int = 3000, pointsPer: Int = 200, duration: Double = 1800,
                        tracks: Int = 4) -> DisplayPiece {
    var trajectories: [DisplayTrajectory] = []
    trajectories.reserveCapacity(count)
    var markers: [DisplayMarker] = []
    let step = duration / Double(count)
    let sa = log2(146.83)                       // a plausible fundamental (D3)
    for i in 0..<count {
        let start = Double(i) * step
        let dur = step * 0.9
        var points: [SIMDPoint] = []
        points.reserveCapacity(pointsPer)
        for j in 0..<pointsPer {
            let u = Double(j) / Double(pointsPer - 1)
            let t = start + u * dur
            let lf = sa + 1.0 + 0.45 * sin(Double(i) * 0.37 + u * 2 * .pi)
            points.append(SIMDPoint(t: t, lf: lf))
        }
        let track = i % tracks
        let string = (i % 7 == 0) ? 1 : 0
        trajectories.append(DisplayTrajectory(id: "t\(i)", track: track, string: string,
                                              points: points, trajectoryID: Int32(i % 14),
                                              isSilent: i % 23 == 0))
        markers.append(DisplayMarker(kind: .pluck, time: start, logFreq: points[0].lf, layer: track))
        if i % 16 == 0 {
            markers.append(DisplayMarker(kind: .phraseDivision, time: start))
        }
        if i % 4 == 0 {
            markers.append(DisplayMarker(kind: .meterPulse, time: start, text: nil,
                                         layer: (i / 4) % 4 == 0 ? 0 : 1))
        }
    }
    var lines: [SargamLine] = []
    for octave in -1...2 {
        let degrees: [(Double, String, Int)] = [
            (0, "S", 0), (2.0 / 12, "R", 2), (4.0 / 12, "G", 2), (5.0 / 12, "m", 2),
            (7.0 / 12, "P", 1), (9.0 / 12, "D", 2), (11.0 / 12, "N", 2),
        ]
        for (offset, label, rank) in degrees {
            lines.append(SargamLine(logFreq: sa + Double(octave) + offset, label: label, rank: rank))
        }
    }
    return DisplayPiece(duration: duration, trajectories: trajectories, sargamLines: lines, markers: markers)
}

func makeSyntheticMelograph(duration: Double, chunks: Int = 40) -> MelographData {
    var out: [[SIMDPoint]] = []
    let sa = log2(146.83)
    for c in 0..<chunks {
        let start = Double(c) / Double(chunks) * duration
        var pts: [SIMDPoint] = []
        for j in 0..<120 {
            let u = Double(j) / 119
            pts.append(SIMDPoint(t: start + u * duration / Double(chunks) * 0.8,
                                 lf: sa + 1.0 + 0.5 * sin(Double(c) + u * 6)))
        }
        out.append(pts)
    }
    return MelographData(chunks: out)
}

func makeBitmapContext(width: Int, height: Int) -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                     bytesPerRow: width * 4, space: cs,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Where the snapshot PNGs go: the session scratchpad if the harness set one, else the
/// system temporary directory.
var snapshotDirectory: URL {
    if let s = ProcessInfo.processInfo.environment["IDTAP_SNAPSHOT_DIR"], !s.isEmpty {
        return URL(fileURLWithPath: s, isDirectory: true)
    }
    return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("idtap-canvas", isDirectory: true)
}

/// Five well-separated, gently sloping trajectories over 20 s — the fixture for hit testing,
/// where "20 points away" has to mean empty space rather than another loop of a steep curve.
func makeFlatPiece() -> DisplayPiece {
    let sa = log2(146.83)
    var trajectories: [DisplayTrajectory] = []
    var markers: [DisplayMarker] = []
    for i in 0..<5 {
        let start = Double(i) * 4
        let base = sa + 0.35 * Double(i)
        var pts: [SIMDPoint] = []
        for j in 0..<80 {
            let u = Double(j) / 79
            pts.append(SIMDPoint(t: start + u * 3.5, lf: base + 0.02 * sin(u * 2 * .pi)))
        }
        trajectories.append(DisplayTrajectory(id: "f\(i)", track: i % 2, string: 0, points: pts,
                                              trajectoryID: Int32(i), isSilent: false))
        markers.append(DisplayMarker(kind: .pluck, time: start, logFreq: base, layer: i % 2))
    }
    return DisplayPiece(duration: 20, trajectories: trajectories,
                        sargamLines: [SargamLine(logFreq: sa, label: "S", rank: 0)], markers: markers)
}
