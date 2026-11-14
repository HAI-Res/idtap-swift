#if os(macOS)
import AppKit
import IDTAPCanvas
import IDTAPCore

/// IDTAP_PERF_TEST=1 with IDTAP_PIECE=<editable piece>: how much drawing each kind of input
/// costs on the open piece (issue #9). It gives the piece a synthetic spectrogram (100 columns a
/// second, as from a real recording) and a melograph, then runs each case with the spectrogram
/// off and on:
///
/// - hover: pointer moves across the plot
/// - drag: a dot dragged up and down at 60 Hz, curves following live
/// - zoom: time zoom steps in and out (what a pinch step does)
/// - scroll: quarter-view scroll steps
/// - zoomed-out hover and scroll: the whole piece on screen
///
/// For each it logs the main thread's whole cost per input (from the event until SwiftUI's
/// update and every redraw have run), the plot / spectrogram / axis passes per input and their
/// cost, and DisplayCache builds. IDTAP_WINDOW_SIZE=WxH sizes the window first. Logs only;
/// exit 0.
@MainActor enum PerfHarness {
    static func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    /// Two hops through the main queue land after the run loop's update pass, so the time to
    /// here includes SwiftUI's update and the redraws it caused.
    static func settle() async {
        for _ in 0..<2 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        // Plot paints are deferred to the frame's commit; commit now so they count.
        CATransaction.flush()
    }

    struct Result {
        var name: String
        var latencies: [Double] = []
        var plot = CanvasPerf.Counter(), spectrogram = CanvasPerf.Counter(), axes = CanvasPerf.Counter()
        var cacheBuilds = CanvasPerf.Counter()
        var bodies: [String: Int] = [:]
        var inputs: Int { latencies.count }
        func pct(_ p: Double) -> Double {
            guard !latencies.isEmpty else { return 0 }
            let s = latencies.sorted()
            return s[min(s.count - 1, Int(Double(s.count - 1) * p))] * 1000
        }
        var line: String {
            let per = { (n: Int) in String(format: "%.2f", Double(n) / Double(max(inputs, 1))) }
            return String(format: "perf: %-26@ n=%3d  latency median %5.1f  p95 %5.1f  max %5.1f ms | plot %@/input × %4.1f ms | spec %@ × %4.1f ms | axes %@ × %4.1f ms | cache builds %@ × %4.1f ms",
                          name as NSString, inputs, pct(0.5), pct(0.95), pct(1),
                          per(plot.count), plot.msEach, per(spectrogram.count), spectrogram.msEach,
                          per(axes.count), axes.msEach, per(cacheBuilds.count), cacheBuilds.msEach)
        }
        /// SwiftUI bodies run per input, busiest first.
        var bodyLine: String {
            let parts = bodies.sorted { $0.value > $1.value }.map { String(format: "%@ %.1f", $0.key, Double($0.value) / Double(max(inputs, 1))) }
            return "perf:   bodies per input: " + (parts.isEmpty ? "none" : parts.joined(separator: ", "))
        }
    }

    /// Runs `inputs` inputs of one kind, `gap` apart, and collects what they cost.
    static func measure(_ name: String, inputs: Int, gap: Duration = .milliseconds(30),
                        _ input: (Int) -> Void) async -> Result {
        // IDTAP_PERF_CASES=hover,drag: only the cases whose names contain one of these.
        if let only = ProcessInfo.processInfo.environment["IDTAP_PERF_CASES"]?.split(separator: ","),
           !only.contains(where: { name.contains($0) }) { return Result(name: name) }
        await settle()
        try? await Task.sleep(for: .milliseconds(200))
        CanvasPerf.reset()
        PerfBodies.counts = [:]
        var r = Result(name: name)
        for i in 0..<inputs {
            let t0 = CFAbsoluteTimeGetCurrent()
            input(i)
            await settle()
            r.latencies.append(CFAbsoluteTimeGetCurrent() - t0)
            try? await Task.sleep(for: gap)
        }
        r.plot = CanvasPerf.plot; r.spectrogram = CanvasPerf.spectrogram
        r.axes = CanvasPerf.axes; r.cacheBuilds = CanvasPerf.cacheBuilds
        r.bodies = PerfBodies.counts
        log(r.line)
        log(r.bodyLine)
        return r
    }

    static func run(doc: DocumentSession) async {
        let env = ProcessInfo.processInfo.environment
        for _ in 0..<80 where !doc.isReady { try? await Task.sleep(for: .milliseconds(100)) }
        guard let nsw = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let content = nsw.contentView else {
            log("perf: no window"); exit(2)
        }
        if let size = env["IDTAP_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            nsw.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) } }
        try? await Task.sleep(for: .milliseconds(800))
        guard let tv = all(TimelineView.self, in: content).first else { log("perf: no timeline"); exit(2) }

        // A recording's worth of spectrogram and a vocal melograph.
        let dur = doc.piece?.duration ?? 60
        let rows = 361, cols = Int(dur * 100)
        var bytes = Data(count: rows * cols)
        bytes.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<p.count { p[i] = UInt8((i &* 2654435761) >> 24 & 0xff) }
        }
        let spectrogram = SpectrogramData(rows: rows, cols: cols, bytes: bytes, logFreqMin: log2(75), logFreqMax: log2(2400), duration: dur)
        var chunks: [[SIMDPoint]] = []
        var t = 0.0
        while t < dur {
            chunks.append((0..<480).map { k in let tt = t + Double(k) / 100; return SIMDPoint(t: tt, lf: 8 + 0.3 * sin(tt)) })
            t += 5
        }
        doc.spectrogram = spectrogram
        doc.melograph = MelographData(chunks: chunks)
        doc.showMelograph = true
        let d = doc.piece?.display
        log("perf: piece \(Int(dur)) s, \(d?.trajectories.count ?? 0) trajectories (\(d?.trajectories.reduce(0) { $0 + $1.points.count } ?? 0) points), \(d?.markers.count ?? 0) markers; window \(Int(tv.bounds.width))×\(Int(tv.bounds.height)) pt at \(nsw.backingScaleFactor)×; view \(String(format: "%.1f", doc.viewport.timeSpan)) s; spectrogram \(rows)×\(cols)")

        // Idle, paused: nothing should draw.
        doc.showSpectrogram = false
        try? await Task.sleep(for: .milliseconds(800))
        CanvasPerf.reset()
        try? await Task.sleep(for: .seconds(2))
        log(String(format: "perf: idle 2 s (paused): plot %d, spec %d, axes %d draws", CanvasPerf.plot.count, CanvasPerf.spectrogram.count, CanvasPerf.axes.count))

        let startView = doc.viewport
        func mouse(_ type: NSEvent.EventType, at p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: tv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: nsw.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .mouseMoved ? 0 : 1)
        }

        for spec in [false, true] {
            let tag = spec ? "spec on" : "spec off"
            doc.showSpectrogram = spec
            doc.viewport = startView
            doc.selection = []
            try? await Task.sleep(for: .milliseconds(600))
            let w = tv.bounds.width, h = tv.bounds.height

            _ = await measure("hover (\(tag))", inputs: 60, gap: .milliseconds(16)) { i in
                let x = w * (0.1 + 0.8 * Double(i) / 59), y = h * (0.3 + 0.4 * sin(Double(i) / 6))
                if let e = mouse(.mouseMoved, at: CGPoint(x: x, y: y)) { tv.mouseMoved(with: e) }
            }

            // Drag the middle dot of a sounding trajectory near the centre of the view.
            let mid = doc.viewport.timeStart + doc.viewport.timeSpan / 2
            if let traj = doc.piece?.display.trajectories
                .filter({ !$0.isSilent && $0.trajectoryID != 0 && $0.points.first.map { abs($0.t - mid) < doc.viewport.timeSpan / 4 } == true })
                .first {
                doc.selectTrajectory(traj.id, extend: false); doc.editSelected()
                try? await Task.sleep(for: .milliseconds(400))
                if let hnd = doc.dragHandles.dropFirst(doc.dragHandles.count / 2).first {
                    let p0 = CGPoint(x: doc.viewport.x(forTime: hnd.time, in: tv.bounds), y: doc.viewport.y(forLogFreq: hnd.logFreq, in: tv.bounds))
                    if let e = mouse(.leftMouseDown, at: p0) { tv.mouseDown(with: e) }
                    _ = await measure("drag a dot (\(tag))", inputs: 90, gap: .milliseconds(16)) { i in
                        let p = CGPoint(x: p0.x + 20 * sin(Double(i) / 9), y: p0.y + 60 * sin(Double(i) / 7))
                        if let e = mouse(.leftMouseDragged, at: p) { tv.mouseDragged(with: e) }
                    }
                    let release = await measure("drag release (\(tag))", inputs: 1) { _ in
                        if let e = mouse(.leftMouseUp, at: p0) { tv.mouseUp(with: e) }
                    }
                    _ = release
                    doc.undo()
                } else { log("perf: no drag handles") }
                doc.selection = []
            } else { log("perf: no trajectory to drag") }
            doc.viewport = startView
            try? await Task.sleep(for: .milliseconds(300))

            _ = await measure("zoom steps (\(tag))", inputs: 24) { i in
                tv.zoom(byFactor: i % 12 < 6 ? 1.15 : 1 / 1.15)
            }
            _ = await measure("scroll steps (\(tag))", inputs: 24) { i in
                doc.scrollView(byFraction: i % 12 < 6 ? 0.25 : -0.25)
            }

            doc.setTimeSpan(doc.timeSpanLimits.upperBound)
            try? await Task.sleep(for: .milliseconds(400))
            _ = await measure("zoomed-out hover (\(tag))", inputs: 30, gap: .milliseconds(16)) { i in
                if let e = mouse(.mouseMoved, at: CGPoint(x: w * (0.1 + 0.8 * Double(i) / 29), y: h / 2)) { tv.mouseMoved(with: e) }
            }
            _ = await measure("zoomed-out zoom in/out (\(tag))", inputs: 12) { i in
                tv.zoom(byFactor: i % 2 == 0 ? 1.15 : 1 / 1.15)
            }
        }
        exit(0)
    }
}
#endif

/// How often the main SwiftUI views' bodies run (IDTAP_PERF_TEST reports them per input).
/// One dictionary increment per body; always on.
@MainActor enum PerfBodies {
    static var counts: [String: Int] = [:]
    static func hit(_ name: String) { counts[name, default: 0] += 1 }
}
