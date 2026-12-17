import XCTest
import CryptoKit
@testable import Vault

/// A stand-in for the sync worker that counts uploads. Registered for URLSession.shared, so Sync talks
/// to it instead of the network.
final class CountingSyncServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) static var version = 0
    nonisolated(unsafe) static var payload: Data?
    nonisolated(unsafe) static var uploads = 0
    nonisolated(unsafe) static var gets = 0

    static func reset() { lock.lock(); version = 0; payload = nil; uploads = 0; gets = 0; lock.unlock() }
    static func counts() -> (gets: Int, uploads: Int) { lock.lock(); defer { lock.unlock() }; return (gets, uploads) }
    /// Another device writes this sealed payload as the next version.
    static func serverWrite(_ sealed: Data) { lock.lock(); version += 1; payload = sealed; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.contains("/v/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let s = Self.self
        s.lock.lock()
        var code = 200
        var body: [String: Any] = [:]
        if request.httpMethod == "PUT" {
            let o = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
            if (o["version"] as? Int) == s.version, let p = (o["payload"] as? String).flatMap({ Data(base64Encoded: $0) }) {
                s.version += 1; s.payload = p; s.uploads += 1
                body = ["version": s.version]
            } else {
                code = 409; body = ["version": s.version, "payload": s.payload?.base64EncodedString() ?? ""]
            }
        } else {
            s.gets += 1
            if let p = s.payload { body = ["version": s.version, "payload": p.base64EncodedString()] } else { code = 404 }
        }
        s.lock.unlock()
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["content-type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func body(of r: URLRequest) -> Data {
        if let b = r.httpBody { return b }
        guard let s = r.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var out = Data(); var buf = [UInt8](repeating: 0, count: 65_536)
        while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; out.append(buf, count: n) }
        return out
    }
}

/// Sync uploads only when something really changed.
@MainActor
final class SyncUploadTests: XCTestCase {
    private var store: VaultStore!
    private var sync: Sync!

    override func setUp() async throws {
        try XCTSkipUnless(Sync.configured, "needs the test sync URL (loopback)")
        URLProtocol.registerClass(CountingSyncServer.self)
        CountingSyncServer.reset()
        Lockout.reset()
        VaultStore().eraseEverything()
        store = VaultStore()
        _ = try store.create(master: "sync-upload-test-master", useBiometrics: false)
        store.finishSetup()
        store.upsert(VaultItem(kind: .login, title: "Example", username: "dave", password: "pw-1", urls: ["example.com"]))
        sync = Sync(store: store)
        sync.enabled = true
    }

    override func tearDown() async throws {
        sync?.enabled = false
        URLProtocol.unregisterClass(CountingSyncServer.self)
        VaultStore().eraseEverything()
    }

    private func poll(_ n: Int) async { for _ in 0..<n { await sync.syncNow() } }
    private func keychainTag() throws -> Data? { try VaultKeychain.readVault()?.tag }

    func testIdlePollsUploadNothingAndRealChangeUploadsOnce() async throws {
        await sync.syncNow()
        XCTAssertEqual(sync.status, "Up to date")
        XCTAssertEqual(CountingSyncServer.counts().uploads, 1, "first sync creates the server copy")

        let tag = try keychainTag()
        await poll(10)
        XCTAssertEqual(CountingSyncServer.counts().gets, 11)
        XCTAssertEqual(CountingSyncServer.counts().uploads, 1, "10 idle polls upload nothing")
        XCTAssertEqual(try keychainTag(), tag, "and do not rewrite the vault on this device")
        XCTAssertEqual(sync.status, "Up to date")

        store.markUsed(store.items[0].id)
        await sync.syncNow()
        XCTAssertEqual(CountingSyncServer.counts().uploads, 2, "using a login uploads exactly once")
        await poll(10)
        XCTAssertEqual(CountingSyncServer.counts().uploads, 2)

        var edited = store.items[0]; edited.setPassword("pw-2")
        store.upsert(edited)
        await sync.syncNow()
        XCTAssertEqual(CountingSyncServer.counts().uploads, 3, "an edit uploads exactly once")
        await poll(3)
        XCTAssertEqual(CountingSyncServer.counts().uploads, 3)
    }

    func testChangeFromAnotherDeviceIsMergedWithoutUploadingItBack() async throws {
        await sync.syncNow()
        let k = try XCTUnwrap(store.syncKey)
        var other = store.payload
        other.items.append(VaultItem(kind: .login, title: "FromMac", username: "u", password: "p", urls: ["mac.example"]))
        other.syncRevision = CountingSyncServer.version + 1
        CountingSyncServer.serverWrite(try VaultCrypto.sealPayload(other, key: k))
        await sync.syncNow()
        XCTAssertTrue(store.items.contains { $0.title == "FromMac" })
        XCTAssertEqual(CountingSyncServer.counts().uploads, 1, "the merged copy equals the server's: nothing to send")
        XCTAssertEqual(sync.status, "Up to date")
    }

    func testAILogAloneDoesNotUpload() async throws {
        await sync.syncNow()
        var p = store.payload
        p.aiLog.append(AIEvent(client: "test", site: "example.com", reason: "test", result: .allowedOnce))
        XCTAssertEqual(Sync.fingerprint(p), Sync.fingerprint(store.payload), "the AI log is not an upload trigger")
        XCTAssertNotEqual(Sync.fingerprint(p, withLog: true), Sync.fingerprint(store.payload, withLog: true))
    }

    func testDeviceStampAtMostEverySixHours() throws {
        let now = Date()
        store.touchDevice(SyncedDevice(id: "dev", name: "iPhone", platform: "iPhone", lastSeen: now))
        let tag = try keychainTag()
        store.touchDevice(SyncedDevice(id: "dev", name: "iPhone", platform: "iPhone", lastSeen: now.addingTimeInterval(5 * 3600)))
        XCTAssertEqual(try keychainTag(), tag, "5 hours later: no new stamp")
        store.touchDevice(SyncedDevice(id: "dev", name: "iPhone", platform: "iPhone", lastSeen: now.addingTimeInterval(6 * 3600 + 1)))
        XCTAssertNotEqual(try keychainTag(), tag, "after 6 hours: stamped")
    }
}

/// Merge housekeeping: old deletion markers, password history and "last used".
final class SyncMergeHousekeepingTests: XCTestCase {
    func testOldTombstonesArePruned() {
        var a = VaultPayload()
        a.deleted = [UUID().uuidString: Date().addingTimeInterval(-181 * 86_400),
                     "recent": Date().addingTimeInterval(-179 * 86_400)]
        let out = Sync.merge(a, VaultPayload())
        XCTAssertEqual(out.deleted?.keys.sorted(), ["recent"])
    }

    func testPasswordHistoryIsCapped() {
        var it = VaultItem(kind: .login, title: "T", password: "p0")
        for i in 1...30 { it.setPassword("p\(i)") }
        XCTAssertEqual(it.history.count, VaultItem.historyLimit)
        XCTAssertEqual(it.history.first?.password, "p29", "newest old password kept first")

        var big = VaultItem(kind: .login, title: "Big")
        big.history = (0..<40).map { PasswordChange(password: "old\($0)", changed: Date()) }
        var p = VaultPayload(); p.items = [big]
        XCTAssertEqual(Sync.merge(p, VaultPayload()).items[0].history.count, VaultItem.historyLimit)
    }

    func testLastUsedSyncsWithoutAnEdit() {
        let it = VaultItem(kind: .login, title: "T")
        var used = it; used.lastUsed = Date()
        var a = VaultPayload(); a.items = [it]
        var b = VaultPayload(); b.items = [used]
        XCTAssertNotNil(Sync.merge(a, b).items[0].lastUsed)
        XCTAssertNotNil(Sync.merge(b, a).items[0].lastUsed)
    }
}
