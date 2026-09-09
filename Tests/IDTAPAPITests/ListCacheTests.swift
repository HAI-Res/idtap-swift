import XCTest
@testable import IDTAPAPI

/// Offline library browsing: the iPad has the media on disk, and the list is the only thing
/// standing between the user and it.
final class ListCacheTests: XCTestCase {
    var server: MockServer!
    var cacheRoot: URL!
    var store: MemoryTokenStore!

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        server.transcriptionsJSON = TranscriptionFixtures.projection
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-list-tests/\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    /// A fresh client sharing the same cache directory — as if the app had been relaunched.
    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testFetchingPersistsTheListForNextLaunch() async throws {
        let first = makeClient()
        XCTAssertNil(first.cachedTranscriptions(), "nothing cached before the first fetch")
        let fetched = try await first.transcriptions()
        XCTAssertEqual(fetched.count, 4)

        let relaunched = makeClient()
        _ = await relaunched.restoreSession()
        let cached = try XCTUnwrap(relaunched.cachedTranscriptions())
        XCTAssertEqual(cached, fetched, "the cached list must round-trip exactly, dates included")

        let list = try XCTUnwrap(relaunched.cachedTranscriptionList())
        XCTAssertEqual(list.userID, TranscriptionFixtures.me)
        XCTAssertEqual(list.fetchedAt.timeIntervalSinceNow, 0, accuracy: 60)
        // Mongo dates carry milliseconds and JSONEncoder's .iso8601 silently drops them,
        // which would make the round trip lossy.
        let mine = try XCTUnwrap(cached.first { $0.id == "63445d13dc8b9023a09747a6" })
        XCTAssertEqual(mine.dateModified?.timeIntervalSince1970 ?? 0, 1709370840.512, accuracy: 0.001)
        XCTAssertTrue(list.summaries.first { $0.id == mine.id }?.canEdit == true,
                      "permissions survive the round trip")
    }

    func testOfflineFallsBackToTheCachedList() async throws {
        let client = makeClient()
        let fetched = try await client.transcriptions()

        // Relaunch, then lose the network — the order the iPad actually experiences.
        let offline = makeClient()
        _ = await offline.restoreSession()
        server.stop()

        let list = try await offline.transcriptionsAllowingCache()
        XCTAssertEqual(list, fetched)

        // ...and the plain call still reports the failure rather than lying.
        do {
            _ = try await offline.transcriptions()
            XCTFail("expected a network failure")
        } catch {}
    }

    /// `/getAllTranscriptions` is public on the real server (logged out you simply see the
    /// public documents), so no route exercises this rule end to end. Test it where it
    /// actually lives instead of teaching the mock a behaviour the server does not have.
    func testOnlyTransportFailuresMayBeAnsweredFromTheCache() {
        XCTAssertTrue(IDTAPClient.shouldFallBackToCache(after: URLError(.notConnectedToInternet)))
        XCTAssertTrue(IDTAPClient.shouldFallBackToCache(after: URLError(.timedOut)))
        XCTAssertTrue(IDTAPClient.shouldFallBackToCache(after: IDTAPAPIError.http(500, "")))
        // A signed-out or revoked user must not keep browsing a signed-in library.
        XCTAssertFalse(IDTAPClient.shouldFallBackToCache(after: IDTAPAPIError.notSignedIn))
        XCTAssertFalse(IDTAPClient.shouldFallBackToCache(after: IDTAPAPIError.http(401, "")))
        XCTAssertFalse(IDTAPClient.shouldFallBackToCache(after: IDTAPAPIError.http(403, "")))
    }

    /// The case the iPad actually hits: launched with no network at all, so /session/me
    /// never answers and the app does not know whose cached list to read.
    func testOfflineColdLaunchStillFindsTheList() async throws {
        let warm = makeClient()
        _ = await warm.restoreSession()
        let fetched = try await warm.transcriptions()

        server.stop()
        let cold = makeClient()
        let user = await cold.restoreSession()
        XCTAssertEqual(user?.uid, TranscriptionFixtures.me, "we fall back to who we were last time")
        let offlineList = try await cold.transcriptionsAllowingCache()
        XCTAssertEqual(offlineList, fetched)
    }

    func testSigningOutForgetsTheRememberedUser() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        _ = try await client.transcriptions()
        await client.signOut()
        XCTAssertNil(client.cache.readUser(server: server.baseURL))

        // and a revoked token forgets it too, without a logout call
        let again = makeClient()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        _ = await again.restoreSession()
        XCTAssertNotNil(again.cache.readUser(server: server.baseURL))
        server.sessionValid = false
        let third = makeClient()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        let revoked = await third.restoreSession()
        XCTAssertNil(revoked)
        XCTAssertNil(third.cache.readUser(server: server.baseURL))
    }

    func testTheCacheIsKeyedByUser() async throws {
        let mine = makeClient()
        _ = try await mine.transcriptions()
        XCTAssertNotNil(mine.cachedTranscriptions())

        // A second account on the same device must not see the first one's list: canEdit
        // was computed for someone else, and private titles would leak.
        server.meDocument["_id"] = TranscriptionFixtures.other
        let theirs = makeClient()
        _ = await theirs.restoreSession()
        XCTAssertEqual(theirs.currentUser?.uid, TranscriptionFixtures.other)
        XCTAssertNil(theirs.cachedTranscriptions())

        // and a signed-out client gets neither
        let anonymous = makeClient()
        XCTAssertNil(anonymous.cachedTranscriptions())
    }

    func testTheCacheIsKeyedByServer() async throws {
        let client = makeClient()
        _ = try await client.transcriptions()

        let other = MockServer()
        try other.start()
        defer { other.stop() }
        store.setToken("session.jwt.v1", for: other.baseURL.absoluteString)
        let againstOther = IDTAPClient(baseURL: other.baseURL, tokenStore: store,
                                       cache: MediaCache(root: cacheRoot))
        _ = await againstOther.restoreSession()
        XCTAssertNil(againstOther.cachedTranscriptions(), "a dev server's list is not swara.studio's")
    }

    func testClearingTheCachedList() async throws {
        let client = makeClient()
        _ = try await client.transcriptions()
        XCTAssertNotNil(client.cachedTranscriptions())
        client.clearCachedTranscriptions()
        XCTAssertNil(client.cachedTranscriptions())
    }

    func testACorruptOrOutdatedFileIsIgnoredRatherThanThrowing() async throws {
        let client = makeClient()
        _ = try await client.transcriptions()
        let file = client.cache.listFile(server: server.baseURL, userID: client.currentUser?.uid)
        try Data("{ not json at all".utf8).write(to: file)
        XCTAssertNil(client.cachedTranscriptions(), "a file from an older release is not an error")
    }

    func testTheListLivesBesideTheMediaNotInsideARecording() async throws {
        let client = makeClient()
        _ = try await client.transcriptions()
        let file = client.cache.listFile(server: server.baseURL, userID: client.currentUser?.uid)
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, "_lists",
                       "audio IDs are 24-char hex, so a leading underscore cannot collide")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        // the filename is safe: the base URL and uid both end up in it
        XCTAssertFalse(file.lastPathComponent.contains("/"))
        XCTAssertTrue(file.lastPathComponent.contains(TranscriptionFixtures.me))
    }
}
