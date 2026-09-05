// Colormaps — the same d3-scale-chromatic ramps the web app uses (shared/types.ts `CMap`),
// baked into 256-entry RGBA tables by scripts/gen-colormaps.mjs.
//
// The spectrogram uploads the chosen table as a 256×1 RGBA texture; the CPU reference in the
// tests uses `rgba(at:)` on the same bytes, so GPU and CPU cannot drift.

import Foundation

public enum Colormap: String, CaseIterable, Sendable, Codable {
    case blues, brBG, buGn, buPu, cividis, cool, cubehelixDefault, gnBu, greens, greys
    case inferno, magma, orRd, oranges, pRGn, piYG, plasma, puBu, puBuGn, puOr
    case puRd, purples, rainbow, rdBu, rdGy, rdPu, rdYlBu, rdYlGn, reds, sinebow
    case spectral, turbo, viridis, warm, ylGn, ylGnBu, ylOrBr, ylOrRd

    /// The web app's identifier, e.g. "interpolateViridis" — what the server and the Vue app
    /// pass around. Round-trips through `init(webName:)`.
    public var webName: String {
        "interpolate" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    public init?(webName: String) {
        guard webName.hasPrefix("interpolate") else { return nil }
        let tail = String(webName.dropFirst("interpolate".count))
        let lowered = tail.prefix(1).lowercased() + tail.dropFirst()
        // Two names are all-caps-ish in d3 (PRGn, BrBG…); the raw values already match once the
        // first character is lowercased.
        guard let c = Colormap(rawValue: lowered) else { return nil }
        self = c
    }

    /// 256 × RGBA8, index 0 = value 0.0. Decoded once per colormap.
    public func rgbaTable() -> [UInt8] {
        if let cached = Colormap.cache.withLock({ $0[self] }) { return cached }
        let table = Colormap.decode(self)
        Colormap.cache.withLock { $0[self] = table }
        return table
    }

    /// The colour for a normalised intensity in 0…1 (nearest entry, exactly what a
    /// `.nearest`-filtered 256×1 texture lookup does).
    public func rgba(at t: Double) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let table = rgbaTable()
        let i = min(max(Int((t * 255).rounded()), 0), 255) * 4
        return (table[i], table[i + 1], table[i + 2], table[i + 3])
    }

    private static func decode(_ c: Colormap) -> [UInt8] {
        guard let s = base64Tables[c], let d = Data(base64Encoded: s), d.count == 256 * 4 else {
            // A missing table is a generator bug, not a runtime condition; fall back to greyscale.
            return (0..<256).flatMap { [UInt8($0), UInt8($0), UInt8($0), 255] }
        }
        return [UInt8](d)
    }

    private static let cache = Mutex<[Colormap: [UInt8]]>([:])
}

/// Minimal lock box; IDTAPCanvas targets macOS 15 / iOS 18 but keeps its own so the package has
/// no dependency on the Synchronization module's availability dance.
final class Mutex<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}
