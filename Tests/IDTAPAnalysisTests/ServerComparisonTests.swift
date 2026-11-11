import Foundation
import XCTest
import IDTAPCanvas
@testable import IDTAPAnalysis

/// Opt-in: IDTAP_COMPARE_MEDIA=<a media-cache folder holding audio.opus, spec_data.u8 or
/// spec_data.gz + spec_shape.json, melograph.json> compares the local analysis with what
/// swara.studio made for the same recording; writes ours to the temporary folder as
/// local_spec_<id>.u8. IDTAP_COMPARE_GAMMA=1 also fits the bin width (`gammaHz`).
///
/// It asserts floors under the lowest values measured on 11 cached server recordings (2026-11-10;
/// solo takes and full mixes): spectrogram correlation 0.74–0.97; with the app's pitch settings,
/// pitch at 34–99% of the server's points and 48–96% of those within 50 cents. YIN and the
/// server's Melodia disagree a lot on full mixes, so these only catch a broken analysis, not drift.
final class ServerComparisonTests: XCTestCase {
    func testAgainstTheServer() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["IDTAP_COMPARE_MEDIA"] else { throw XCTSkip("IDTAP_COMPARE_MEDIA not set") }
        let dir = URL(fileURLWithPath: dirPath)
        let shape = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("spec_shape.json"))) as! [String: Any]
        let rc = shape["shape"] as! [Int]
        let server = try Data(contentsOf: dir.appendingPathComponent("spec_data.u8"))
        XCTAssertEqual(server.count, rc[0] * rc[1])
        let t0 = Date()
        let ours = try LocalAnalysis.analyse(url: dir.appendingPathComponent("audio.opus"))
        print("compare: analysed \(String(format: "%.1f", ours.duration)) s in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        let s = ours.spectrogram
        print("compare: rows \(s.rows) vs \(rc[0]); cols \(s.cols) vs \(rc[1]) (s/col ours \(ours.duration / Double(s.cols)), server \(ours.duration / Double(rc[1])))")
        // Pearson correlation over the shared rows, server columns mapped to ours by time.
        let rows = min(s.rows, rc[0])
        var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0, n = 0.0
        server.withUnsafeBytes { sp in
            s.bytes.withUnsafeBytes { op in
                let a = sp.bindMemory(to: UInt8.self), b = op.bindMemory(to: UInt8.self)
                for c in stride(from: 0, to: rc[1], by: 4) {
                    let oc = min(s.cols - 1, Int(Double(c) * Double(s.cols) / Double(rc[1])))
                    for r in 0..<rows {
                        let x = Double(a[r * rc[1] + c]), y = Double(b[r * s.cols + oc])
                        sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y; n += 1
                    }
                }
            }
        }
        let corr = (n * sxy - sx * sy) / ((n * sxx - sx * sx).squareRoot() * (n * syy - sy * sy).squareRoot())
        print("compare: spectrogram correlation \(String(format: "%.3f", corr)); means server \(String(format: "%.0f", sx / n)), ours \(String(format: "%.0f", sy / n))")
        XCTAssertGreaterThan(corr, 0.65, "spectrogram correlation with the server's")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("local_spec_\(dir.lastPathComponent).u8")
        try s.bytes.write(to: tmp)
        print("compare: ours written to \(tmp.path) (\(s.rows)x\(s.cols))")

        // Bin width: which gamma matches the server best, on the first 3 minutes.
        if ProcessInfo.processInfo.environment["IDTAP_COMPARE_GAMMA"] != nil {
            let xs = try LocalAnalysis.monoSamples(of: dir.appendingPathComponent("audio.opus"), sampleRate: LocalAnalysis.cqRate)
            let part = Array(xs.prefix(Int(180 * LocalAnalysis.cqRate)))
            for g in [0.0, 2, 4, 7, 12, 20] {
                let t = Date()
                let sp = LocalAnalysis.spectrogram(samples: part, duration: 180, gamma: g)
                var a = [Double](), b = [Double]()
                server.withUnsafeBytes { srv in
                    sp.bytes.withUnsafeBytes { o in
                        let x = srv.bindMemory(to: UInt8.self), y = o.bindMemory(to: UInt8.self)
                        for c in stride(from: 0, to: min(sp.cols, rc[1]), by: 3) { for r in 0..<sp.rows { a.append(Double(x[r * rc[1] + c])); b.append(Double(y[r * sp.cols + c])) } }
                    }
                }
                let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
                var sab = 0.0, saa = 0.0, sbb = 0.0
                for i in a.indices { sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb) }
                print("compare: gamma \(g): correlation \(String(format: "%.3f", sab / (saa * sbb).squareRoot())) (3 min in \(String(format: "%.1f", Date().timeIntervalSince(t))) s, FFT 2^\(LocalAnalysis.fftLog2(sampleRate: LocalAnalysis.cqRate, gamma: g)))")
            }
        }
        // Melograph: server points vs ours at the same time.
        let mj = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("melograph.json"))) as! [String: Any]
        let chunks = mj["data_chunks"] as! [[Double]], starts = mj["time_chunk_starts"] as! [Double], inc = mj["time_increment"] as! Double
        var serverPts: [(Double, Double)] = []
        for (i, ch) in chunks.enumerated() { for (j, hz) in ch.enumerated() where hz > 0 { serverPts.append((starts[i] + Double(j) * inc, hz)) } }
        let x = try LocalAnalysis.monoSamples(of: dir.appendingPathComponent("audio.opus"), sampleRate: LocalAnalysis.pitchRate)
        let centre = Double(LocalAnalysis.pitchWindow) / LocalAnalysis.pitchRate / 2
        let frameSeconds = Double(LocalAnalysis.pitchHop) / LocalAnalysis.pitchRate
        let settings: [(Float, Bool)] = [(0.15, false), (0.15, true), (0.2, true), (0.25, true), (0.3, true)]
        for (th, fold) in settings {
            let p = LocalAnalysis.pitch(samples: x, threshold: th, foldOctaves: fold)
            var serverVoiced = [Bool](repeating: false, count: p.hz.count)
            var voiced = 0, within50 = 0, octave = 0
            for (t, hz) in serverPts {
                let i = Int(((t - centre) / frameSeconds).rounded())
                guard i >= 0, i < p.hz.count else { continue }
                for k in max(0, i - 2)...min(p.hz.count - 1, i + 2) { serverVoiced[k] = true }
                guard p.hz[i] > 0 else { continue }
                voiced += 1
                let cents = 1200 * log2(Double(p.hz[i]) / hz)
                if abs(cents) < 50 { within50 += 1 } else if abs(abs(cents) - 1200) < 50 { octave += 1 }
            }
            let ours = p.hz.indices.filter { p.hz[$0] > 0 }
            let extra = ours.filter { !serverVoiced[$0] }.count
            func pc(_ a: Int, _ b: Int) -> String { String(format: "%.0f%%", 100 * Double(a) / Double(max(1, b))) }
            print("compare: YIN \(th) fold \(fold): voiced at server points \(pc(voiced, serverPts.count)), within 50 c \(pc(within50, voiced)), octave off \(pc(octave, voiced)); ours voiced where the server is not \(pc(extra, ours.count))")
            if th == LocalAnalysis.yinThreshold && fold {               // the settings the app uses
                XCTAssertGreaterThan(Double(voiced) / Double(max(1, serverPts.count)), 0.25, "share of the server's pitch points we also find")
                XCTAssertGreaterThan(Double(within50) / Double(max(1, voiced)), 0.4, "share of those within 50 cents of the server's")
            }
        }
    }
}
