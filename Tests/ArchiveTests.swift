import XCTest
@testable import CyLibrarian

final class TestProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int, [String: String], JSON))?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "unit.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let result = try Self.lock.withLock { try XCTUnwrap(Self.handler)(request) }
            let response = HTTPURLResponse(url: request.url!, statusCode: result.0, httpVersion: nil,
                                           headerFields: result.1)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONEncoder().encode(result.2))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor
final class ArchiveTests: XCTestCase {
    private func api(_ handler: @escaping (URLRequest) throws -> (Int, [String: String], JSON)) -> ArchiveAPI {
        TestProtocol.lock.withLock { TestProtocol.handler = handler }
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [TestProtocol.self]
        settings.httpShouldSetCookies = false
        return ArchiveAPI(origin: URL(string: "https://unit.invalid")!, password: "fixture-password",
                          session: URLSession(configuration: settings))
    }

    nonisolated private func login(_ request: URLRequest) -> (Int, [String: String], JSON)? {
        request.url?.lastPathComponent == "login"
            ? (200, ["Set-Cookie": "__Secure-canalave=test; Path=/; Secure"], .object(["found": .bool(true)])) : nil
    }

    func testAddressRejectsNonOrigins() throws {
        for value in ["http://archive.test", "https://a:b@archive.test", "https://archive.test/canalave",
                      "https://archive.test?password=x", "https://archive.test#x", "https://archive.test:99999",
                      "https://archive.test\n"] {
            XCTAssertThrowsError(try PortalAddress.validate(value), value)
        }
        XCTAssertEqual(try PortalAddress.validate("https://ARCHIVE.test:8443/").absoluteString, "https://archive.test:8443")
    }

    func testSearchOrderAndTrashContract() {
        var filter = BrowseFilter(query: "beach, pool, red_shirt", contributors: ["Fixture"], includeTags: ["summer"])
        let args = filter.arguments(offset: 30, nsfw: false, timeline: true)
        XCTAssertEqual(args["query"], .string("beach, pool, red_shirt"))
        XCTAssertEqual(args["timeline"], .bool(false))
        filter.trash = true
        let trash = filter.arguments(offset: 30, nsfw: true)
        XCTAssertEqual(Set(trash.keys), ["item_kind", "query", "offset", "include_nsfw", "nsfw_only"])
        XCTAssertEqual(trash["nsfw_only"], .bool(true))
    }

    func testAnchorPrefersVisibleSurvivorThenPrecedingItem() {
        let items = ["a", "b", "c", "d", "e", "f"]
        XCTAssertEqual(Selection.anchor(items: items, visible: ["d", "e"], removing: ["a", "d"]), "e")
        XCTAssertEqual(Selection.anchor(items: items, visible: ["d", "e"], removing: ["c", "d", "e"]), "b")
        XCTAssertEqual(Selection.anchor(items: items, visible: ["a", "b"], removing: ["a", "b"]), "c")
        XCTAssertNil(Selection.anchor(items: items, visible: ["a"], removing: Set(items)))
    }

    func testRangeUsesMajorityWithoutChangingOutsideSelection() {
        let items = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(Selection.range(items: items, selection: ["a", "b", "c"], from: 1, to: 3), ["a"])
        XCTAssertEqual(Selection.range(items: items, selection: ["a", "b"], from: 3, to: 1), ["a", "b", "c", "d"])
    }

    func testOnlyAppliedTagsDisplaceAnItem() {
        let model = BrowseModel(filter: BrowseFilter(excludeTags: ["blocked_tag"]))
        XCTAssertFalse(model.apply(id: "a", result: .object([
            "found": .bool(true), "applied_tags": .strings([]), "marked_nsfw": .bool(false),
        ]), operation: "tag", arguments: ["tag_name": .string("blocked_tag")], nsfw: false))
        XCTAssertTrue(model.apply(id: "a", result: .object([
            "found": .bool(true), "applied_tags": .strings(["blocked_tag"]), "marked_nsfw": .bool(false),
        ]), operation: "tag", arguments: [:], nsfw: false))
        XCTAssertTrue(model.apply(id: "a", result: .object([
            "found": .bool(true), "applied_tags": .strings([]), "marked_nsfw": .bool(true),
        ]), operation: "tag", arguments: [:], nsfw: false))
    }

    func testSessionAndPayloadRenewAfterUnauthorizedResponse() async throws {
        var logins = 0, calls = 0
        let api = api { request in
            if request.url?.lastPathComponent == "login" {
                logins += 1
                XCTAssertEqual(FixtureProtocol.arguments(request)["password"], .string("fixture-password"))
                return (200, ["Set-Cookie": "__Secure-canalave=\(logins); Secure"], .object(["found": .bool(true)]))
            }
            calls += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://unit.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "__Secure-canalave=\(logins)")
            XCTAssertEqual(FixtureProtocol.arguments(request)["query"], .string("beach, red_shirt"))
            return (calls == 1 ? 401 : 200, [:], .object(["items": .array([])]))
        }
        _ = try await api.call("browse", ["query": .string("beach, red_shirt")])
        XCTAssertEqual(logins, 2)
        XCTAssertEqual(calls, 2)
        await api.close()
    }

    func testConcurrentCallsShareLogin() async throws {
        var logins = 0
        let api = api { request in
            if let value = self.login(request) { logins += 1; return value }
            return (200, [:], .object(["found": .bool(true)]))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = try await api.call("status") } }
            try await group.waitForAll()
        }
        XCTAssertEqual(logins, 1)
        await api.close()
    }

    func testUploadUsesDigestAndEncodedNames() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        let digest = try FileDigest.sha256(file)
        XCTAssertEqual(digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var uploaded = false
        let api = api { request in
            if let value = self.login(request) { return value }
            XCTAssertEqual(request.url?.path, "/canalave/mobile/upload")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Content-SHA256"), digest)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Filename"), Data("photo one.jpg".utf8).base64EncodedString())
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Contributor"), Data("Fixture User".utf8).base64EncodedString())
            uploaded = true
            return (200, [:], .object(["found": .bool(true)]))
        }
        _ = try await api.upload(file: file, name: "photo one.jpg", contributor: "Fixture User", digest: digest)
        XCTAssertTrue(uploaded)
        await api.close()
    }

    func testFailedRenewalStopsAfterOneRetry() async throws {
        var calls = 0
        let api = api { request in
            if let value = self.login(request) { return value }
            calls += 1
            return (401, [:], .object([:]))
        }
        do {
            _ = try await api.call("status")
            XCTFail("Unauthorized response accepted")
        } catch CanalaveError.session {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(calls, 2)
        await api.close()
    }

    func testPortalSecretsUseCanonicalDistinctOrigins() {
        XCTAssertEqual(Vault.account("password", origin: "https://ARCHIVE.test/"),
                       Vault.account("password", origin: "https://archive.test"))
        XCTAssertNotEqual(Vault.account("password", origin: "https://one.test"),
                          Vault.account("password", origin: "https://two.test"))
        XCTAssertNotEqual(Vault.account("password", origin: "https://one.test"),
                          Vault.account("certificate", origin: "https://one.test"))
    }

    func testTextEditUsesServerCodePointOffsets() {
        let edit = TextEdit(before: "A\u{1f469}\u{200d}\u{1f4bb} blue shirt", after: "A\u{1f469}\u{200d}\u{1f4bb} red shirt")
        XCTAssertEqual(edit.start, 5)
        XCTAssertEqual(edit.deleted, 4)
        XCTAssertEqual(edit.replacement, "red")
        let original = String(repeating: "large chapter ", count: 30000)
        let insertion = TextEdit(before: original, after: original + "x")
        XCTAssertEqual(insertion.deleted, 0)
        XCTAssertEqual(insertion.replacement, "x")
    }

    func testIncrementalRemovalAdjustsOffsetAndTimeline() async throws {
        var offsets: [Int] = []
        let api = api { request in
            if let value = self.login(request) { return value }
            let offset = FixtureProtocol.arguments(request)["offset"].int
            offsets.append(offset)
            let items = offset == 0 ? (0..<3).map(FixtureProtocol.item) : (3..<6).map(FixtureProtocol.item)
            return (200, [:], .object([
                "items": .array(items), "more": .bool(offset == 0), "total": .integer(offset == 0 ? 6 : 4),
                "timeline": .array([.object(["year": .string("2025"), "count": .integer(6)])]),
            ]))
        }
        let model = BrowseModel(filter: BrowseFilter())
        model.load(api: api, nsfw: false)
        try await wait(model)
        model.remove(Set(model.items.prefix(2).map(\.id)))
        XCTAssertEqual(model.years.first?["count"].int, 4)
        model.load(api: api, nsfw: false)
        try await wait(model)
        XCTAssertEqual(offsets, [0, 1])
        XCTAssertEqual(model.items.count, 4)
        await api.close()
    }

    func testLedgerResetsModifiedAssetsAndIsolatesKeys() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let ledger = try BackupLedger(url: file)
        var entry = try ledger.entry(key: "first-origin-and-contributor", version: 1, now: 100)
        entry.checked = 200
        entry.digest = "accepted"
        try ledger.save(entry, key: "first-origin-and-contributor", version: 1)
        XCTAssertEqual(try ledger.entry(key: "first-origin-and-contributor", version: 1, now: 300).checked, 200)
        XCTAssertEqual(try ledger.entry(key: "second-origin-and-contributor", version: 1, now: 300).checked, 0)
        let changed = try ledger.entry(key: "first-origin-and-contributor", version: 2, now: 400)
        XCTAssertEqual(changed.discovered, 400)
        XCTAssertEqual(changed.digest, "")
    }

    private func wait(_ model: BrowseModel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.loading && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.loading)
        XCTAssertNil(model.error)
    }
}
