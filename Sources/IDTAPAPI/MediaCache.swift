// On-disk media cache, keyed by audio ID.
//
//   <caches>/studio.swara.idtap/media/<audioID>/
//       audio.opus | audio.mp3 | audio.wav
//       spec_data.gz          as downloaded
//       spec_data.u8          gunzipped once, what the canvas actually reads
//       spec_shape.json       {"shape":[rows, cols]}
//       melograph.json
//
// Caches, not Application Support: these files are all re-downloadable, so the system may
// evict them under pressure and the app must cope (it does — a missing file downloads
// again). The server answers `no-store`, so HTTP caching plays no part; completeness is
// decided by comparing the file's size against a HEAD Content-Length.

import Foundation

public enum AudioFormat: String, Codable, Sendable, CaseIterable {
    case opus, mp3, wav
    /// Server path for a given audio ID (`/audio/opus/<id>.opus`).
    public func path(audioID: String) -> String { "/audio/\(rawValue)/\(audioID).\(rawValue)" }
    public var fileName: String { "audio.\(rawValue)" }
}

public final class MediaCache: @unchecked Sendable {
    public let root: URL

    public init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            let caches = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true))
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            // On iOS the caches directory is already inside the app container, so the same
            // path expression is right on both platforms.
            self.root = caches.appendingPathComponent("studio.swara.idtap/media", isDirectory: true)
        }
    }

    public func directory(audioID: String) -> URL {
        root.appendingPathComponent(audioID, isDirectory: true)
    }

    public func file(audioID: String, named name: String) -> URL {
        directory(audioID: audioID).appendingPathComponent(name)
    }

    public func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64
    }

    public func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Delete everything cached for one recording.
    public func evict(audioID: String) throws {
        let dir = directory(audioID: audioID)
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    public func evictAll() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    /// Bytes currently held, for a "clear downloads" affordance.
    public func totalBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64(((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil) ?? 0)
        }
        return total
    }
}
