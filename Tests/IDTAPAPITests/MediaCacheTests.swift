import XCTest
@testable import IDTAPAPI

final class MediaCacheTests: XCTestCase {
    var server: MockServer!
    var cacheRoot: URL!
    var store: MemoryTokenStore!
    let audioID = "63445c9edc8b9023a0974789"

    /// A stand-in spectrogram: 361 frequency bins × 400 frames of uint8, gzipped as the
    /// server stores it.
    static let specMatrix: Data = {
        var d = Data(count: 361 * 400)
        for i in 0..<d.count { d[i] = UInt8((i &* 37 &+ 11) & 0xff) }
        return d
    }()

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-media-tests/\(UUID().uuidString)", isDirectory: true)

        var opus = Data("OggS".utf8)                 // not real opus; only its bytes matter here
        opus.append(Data((0..<200_000).map { UInt8($0 & 0xff) }))
        server.staticFiles["/audio/opus/\(audioID).opus"] = opus
        server.staticFiles["/audio/mp3/\(audioID).mp3"] = Data("ID3-mp3-bytes".utf8)
        server.staticFiles["/spec_data/\(audioID)/spec_data.gz"] = try Gzip.deflate(Self.specMatrix)
        server.staticFiles["/spec_data/\(audioID)/spec_shape.json"] = Data(#"{"shape":[361,400]}"#.utf8)
        server.staticFiles["/melographs/\(audioID)/melograph.json"] = Data(#"{"melograph":[1,2,3]}"#.utf8)
    }

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testDownloadsEverythingAndGunzipsTheSpectrogram() async throws {
        let client = makeClient()
        var seen: [Double] = []
        let bundle = try await client.media(audioID: audioID) { seen.append($0) }

        XCTAssertEqual(try Data(contentsOf: bundle.audioURL),
                       server.staticFiles["/audio/opus/\(audioID).opus"])
        XCTAssertEqual(bundle.audioURL.lastPathComponent, "audio.opus")
        XCTAssertNotNil(bundle.specShapeURL)
        XCTAssertNotNil(bundle.melographURL)

        // The canvas reads raw bytes, so the gunzip has to have happened at download time.
        let specBytes = try XCTUnwrap(bundle.specBytesURL)
        XCTAssertEqual(specBytes.lastPathComponent, "spec_data.u8")
        XCTAssertEqual(try Data(contentsOf: specBytes), Self.specMatrix)

        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen.last!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(seen, seen.sorted(), "progress must never go backwards")
    }

    func testSecondCallIsANoOp() async throws {
        let client = makeClient()
        _ = try await client.media(audioID: audioID)
        server.clearRequests()

        let bundle = try await client.media(audioID: audioID)
        XCTAssertNotNil(bundle.specBytesURL)
        let methods = Set(server.requests.map { $0.method })
        XCTAssertEqual(methods, ["HEAD"], "a cached file is confirmed with HEAD, never re-fetched")
        XCTAssertEqual(server.requests.count, 4, "one HEAD per cached item")
    }

    func testAChangedRemoteSizeForcesARefetch() async throws {
        let client = makeClient()
        _ = try await client.media(audioID: audioID)
        // The recording was re-encoded on the server.
        server.staticFiles["/audio/opus/\(audioID).opus"] = Data((0..<300_000).map { UInt8($0 & 0xff) })
        server.clearRequests()

        let bundle = try await client.media(audioID: audioID)
        XCTAssertEqual(try Data(contentsOf: bundle.audioURL).count, 300_000)
        XCTAssertTrue(server.requests.contains { $0.method == "GET" && $0.path.hasSuffix(".opus") })
    }

    func testResumesAfterATruncatedResponse() async throws {
        let path = "/audio/opus/\(audioID).opus"
        server.truncateOnce = [path]
        let client = makeClient()
        let bundle = try await client.media(audioID: audioID)

        XCTAssertEqual(try Data(contentsOf: bundle.audioURL), server.staticFiles[path],
                       "the resumed download must reassemble the exact bytes")
        let gets = server.requests.filter { $0.method == "GET" && $0.path == path }
        XCTAssertEqual(gets.count, 2, "one truncated attempt, one resume")
        XCTAssertNil(gets[0].headers["range"])
        let resumeRange = try XCTUnwrap(gets[1].headers["range"])
        XCTAssertTrue(resumeRange.hasPrefix("bytes="), resumeRange)
        let from = Int(resumeRange.dropFirst("bytes=".count).replacingOccurrences(of: "-", with: ""))!
        XCTAssertGreaterThan(from, 0, "it must continue where it stopped, not start over")

        // no .part files left behind
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: cacheRoot.appendingPathComponent(audioID).path)
        XCTAssertFalse(leftovers.contains { $0.hasSuffix(".part") }, "\(leftovers)")
    }

    func testMissingOptionalLayersAreNotFatal() async throws {
        server.missing = ["/spec_data/\(audioID)/spec_data.gz",
                          "/spec_data/\(audioID)/spec_shape.json",
                          "/melographs/\(audioID)/melograph.json"]
        let bundle = try await makeClient().media(audioID: audioID)
        XCTAssertNil(bundle.specDataURL)
        XCTAssertNil(bundle.specBytesURL)
        XCTAssertNil(bundle.melographURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.audioURL.path),
                      "a piece with no spectrogram still plays")
    }

    func testMissingAudioIsFatal() async throws {
        server.missing = ["/audio/opus/\(audioID).opus"]
        do {
            _ = try await makeClient().media(audioID: audioID)
            XCTFail("expected a failure without audio")
        } catch {
            // DownloadError.badStatus(404) or IDTAPAPIError.http(404, _)
        }
    }

    func testPreferredFormatSwitchesTheRoute() async throws {
        let client = makeClient()
        client.preferredAudioFormat = .mp3
        let bundle = try await client.media(audioID: audioID)
        XCTAssertEqual(bundle.audioURL.lastPathComponent, "audio.mp3")
        XCTAssertEqual(try Data(contentsOf: bundle.audioURL), Data("ID3-mp3-bytes".utf8))
        XCTAssertTrue(server.requests.contains { $0.path == "/audio/mp3/\(audioID).mp3" })
    }

    func testMediaRequestsCarryTheSessionCookie() async throws {
        _ = try await makeClient().media(audioID: audioID)
        // Static media needs no auth today, but the cookie goes out anyway so the routes
        // can be locked down server-side without a client release.
        let media = server.requests.filter { $0.path.hasSuffix(".opus") }
        XCTAssertFalse(media.isEmpty)
        XCTAssertTrue(media.allSatisfy { $0.cookieSID == "session.jwt.v1" })
        XCTAssertTrue(media.allSatisfy { $0.headers["x-idtap-client"] == Transport.clientHeader })
    }

    func testCacheLayoutAndEviction() async throws {
        let client = makeClient()
        _ = try await client.media(audioID: audioID)
        let dir = client.cache.directory(audioID: audioID)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(names, ["audio.opus", "spec_data.gz", "spec_data.u8", "spec_shape.json", "melograph.json"])
        XCTAssertGreaterThan(client.cache.totalBytes(), 0)

        try client.cache.evict(audioID: audioID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testDefaultCacheRootIsUnderCaches() {
        let root = MediaCache().root.path
        XCTAssertTrue(root.contains("studio.swara.idtap/media"), root)
        XCTAssertTrue(root.contains("Caches"), root)
    }
}
