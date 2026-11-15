#if os(macOS)
import SwiftUI
import IDTAPCore
import AppKit

/// Where a match sits: its time span and the pitch range (log2 Hz) it covers.
enum MatchGeometry {
    struct Range: Equatable { var lo: Double; var hi: Double }

    static func sounding(_ a: QueryAnswer) -> [Trajectory] { a.trajectories.filter { $0.id != 12 } }

    /// The match's own pitch range, with a little room above and below.
    static func range(_ a: QueryAnswer) -> Range? {
        let logs = sounding(a).flatMap(\.pitches).map(\.logFreq)
        guard let lo = logs.min(), let hi = logs.max() else { return nil }
        let pad = 0.12
        let mid = (lo + hi) / 2, half = max((hi - lo) / 2 + pad, 0.3)
        return Range(lo: mid - half, hi: mid + half)
    }

    /// One range for every match (Common Pitch Range).
    static func commonRange(_ answers: [QueryAnswer]) -> Range? {
        let rs = answers.compactMap(range)
        guard let lo = rs.map(\.lo).min(), let hi = rs.map(\.hi).max() else { return nil }
        return Range(lo: lo, hi: hi)
    }

    /// Each sounding trajectory as (time, log2 Hz) points in piece time.
    static func curves(_ a: QueryAnswer, piece: Piece, track: Int, samplesPerSecond: Double = 60) -> [[(t: Double, y: Double)]] {
        let phrases = piece.phraseGrid.indices.contains(track) ? piece.phraseGrid[track] : []
        return sounding(a).map { traj in
            let phraseStart = traj.phraseIdx.flatMap { phrases.indices.contains($0) ? phrases[$0].startTime : nil } ?? 0
            let start = phraseStart + (traj.startTime ?? 0)
            let n = max(6, Int(traj.durTot * samplesPerSecond))
            return (0...n).map { i in
                let x = Double(i) / Double(n)
                return (start + x * traj.durTot, traj.compute(x, logScale: true))
            }
        }
    }
}

/// One match drawn small: the raga's pitch lines, the match's trajectories, its title.
struct MatchThumbnail: View {
    let answer: QueryAnswer
    let piece: Piece
    let track: Int
    /// nil: the match's own range.
    let range: MatchGeometry.Range?
    var highlighted = false

    static let height: CGFloat = 150

    /// Wider for longer matches, as the web's proportional display.
    static func width(for duration: Double, longest: Double) -> CGFloat {
        guard longest > 0 else { return 220 }
        return CGFloat(160 + 360 * min(1, duration / longest))
    }

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(highlighted ? Color.accentColor : Color.secondary.opacity(0.35),
                                                                     lineWidth: highlighted ? 2 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let titleH: CGFloat = 20, left: CGFloat = 30, right: CGFloat = 8, bottom: CGFloat = 8
        let plot = CGRect(x: left, y: titleH, width: size.width - left - right, height: size.height - titleH - bottom)
        ctx.draw(Text(answer.title).font(.caption.weight(.semibold)).foregroundColor(.primary),
                 at: CGPoint(x: 8, y: 10), anchor: .leading)
        ctx.draw(Text(String(format: "%.1f s", answer.duration)).font(.caption2.monospacedDigit()).foregroundColor(.secondary),
                 at: CGPoint(x: size.width - 8, y: 10), anchor: .trailing)
        guard let r = range ?? MatchGeometry.range(answer), r.hi > r.lo, answer.duration > 0 else { return }
        func y(_ log: Double) -> CGFloat { plot.maxY - CGFloat((log - r.lo) / (r.hi - r.lo)) * plot.height }
        func x(_ t: Double) -> CGFloat { plot.minX + CGFloat((t - answer.startTime) / answer.duration) * plot.width }

        // The raga's pitches as lines, Sa and Pa stronger (as the editor draws them).
        let pitches = piece.raga.getPitches(low: pow(2, r.lo), high: pow(2, r.hi))
        // Labels only where they fit: every pitch when there's room, else Sa and Pa, else Sa.
        let gap = pitches.count > 1 ? plot.height / CGFloat(pitches.count - 1) : plot.height
        func labelled(_ p: Pitch) -> Bool { gap >= 11 || (gap * 3 >= 11 && (p.swara == 0 || p.swara == 4)) || p.swara == 0 }
        for p in pitches {
            let yy = y(p.logFreq)
            var line = Path(); line.move(to: CGPoint(x: plot.minX, y: yy)); line.addLine(to: CGPoint(x: plot.maxX, y: yy))
            let strong = p.swara == 0 || p.swara == 4
            ctx.stroke(line, with: .color(.secondary.opacity(strong ? 0.55 : 0.25)), lineWidth: strong ? 1 : 0.6)
            if labelled(p) {
                ctx.draw(Text(p.octavedSargamLetter).font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: left - 4, y: yy), anchor: .trailing)
            }
        }
        let color = WebTheme.trackColor(track)
        for curve in MatchGeometry.curves(answer, piece: piece, track: track) {
            var path = Path()
            for (i, pt) in curve.enumerated() {
                let p = CGPoint(x: x(pt.t), y: y(pt.y))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    #if os(macOS)
    /// The thumbnail as an image (Copy Image, Export Results…), at twice the size for sharpness.
    static func image(answer: QueryAnswer, piece: Piece, track: Int, range: MatchGeometry.Range?, width: CGFloat = 480) -> NSImage? {
        let view = MatchThumbnail(answer: answer, piece: piece, track: track, range: range)
            .frame(width: width, height: height)
            .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: view)
        r.scale = 2
        return r.nsImage
    }

    static func png(answer: QueryAnswer, piece: Piece, track: Int, range: MatchGeometry.Range?) -> Data? {
        guard let img = image(answer: answer, piece: piece, track: track, range: range),
              let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
    #endif
}
#endif
