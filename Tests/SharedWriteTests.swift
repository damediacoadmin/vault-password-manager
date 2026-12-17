import XCTest
@testable import Vault

/// Two VaultStore instances on the same (test) Keychain stand in for the app and an AutoFill extension:
/// each holds its own copy of the vault in memory. No write may erase what the other one saved.
@MainActor
final class SharedWriteTests: XCTestCase {
    private let master = "test-only-shared-write-pw"

    override func setUp() async throws {
        let s = VaultStore()
        s.eraseEverything()
        _ = try s.create(master: master, useBiometrics: false)
        s.finishSetup()
        s.lock()
    }

    override func tearDown() async throws { VaultStore().eraseEverything() }

    private func open() throws -> VaultStore {
        let s = VaultStore()
        try s.unlock(master: master)
        return s
    }

    /// What a fresh process would read from the Keychain right now.
    private func storedTitles() throws -> Set<String> {
        let s = try open()
        defer { s.lock() }
        return Set(s.items.map(\.title))
    }

    private func login(_ title: String) -> VaultItem {
        VaultItem(kind: .login, title: title, username: "u", password: "p-\(title)", urls: ["\(title.lowercased()).example"])
    }

    // (a) B (AutoFill) adds a login, then stale A (the app) changes something else.
    func testStaleAppMutationKeepsAutoFillLogin() throws {
        let a = try open(), b = try open()
        b.upsert(login("FromAutoFill"))
        a.upsert(login("FromApp"))
        XCTAssertEqual(try storedTitles(), ["FromAutoFill", "FromApp"])
        XCTAssertEqual(Set(a.items.map(\.title)), ["FromAutoFill", "FromApp"], "the app shows the merged vault")
        XCTAssertNil(a.lastError)
    }

    // (b) The stale write is the sync layer: touchDevice and applyRemote.
    func testSyncWritesKeepAutoFillLogin() throws {
        let a = try open(), b = try open()
        b.addPasskey(WebAuthn.newPasskey(rpID: "passkey.example", userName: "dave", userHandle: Data([1])))
        a.touchDevice(SyncedDevice(id: "dev-1", name: "Test", platform: "iPhone", lastSeen: Date()))
        var remote = VaultPayload(); remote.items = [login("FromServer")]
        a.applyRemote(remote)
        let c = try open()
        XCTAssertEqual(Set(c.items.map(\.title)), ["passkey.example", "FromServer"])
        XCTAssertEqual(c.passkeys(for: "passkey.example").count, 1)
        XCTAssertEqual(c.payload.devices?.map(\.id), ["dev-1"])
    }

    // (c) A adds, then stale B saves.
    func testStaleExtensionSaveKeepsAppItem() throws {
        let a = try open(), b = try open()
        a.upsert(login("FromApp"))
        b.upsert(login("FromAutoFill"))
        XCTAssertEqual(try storedTitles(), ["FromApp", "FromAutoFill"])
    }

    // (d) Both edit different existing items.
    func testBothEditDifferentItems() throws {
        let seed = try open()
        let x = login("X"), y = login("Y")
        seed.add([x, y])
        let a = try open(), b = try open()
        var ax = x; ax.password = "edited-by-a"
        var by = y; by.password = "edited-by-b"
        a.upsert(ax)
        b.upsert(by)
        let c = try open()
        XCTAssertEqual(c.items.first { $0.id == x.id }?.password, "edited-by-a")
        XCTAssertEqual(c.items.first { $0.id == y.id }?.password, "edited-by-b")
    }

    // (e) One deletes an item the other did not touch; the other's stale copy must not bring it back.
    func testDeleteSticksAgainstStaleCopy() throws {
        let seed = try open()
        let x = login("X"), y = login("Y")
        seed.add([x, y])
        let a = try open(), b = try open()
        a.delete(x.id)
        var by = y; by.notes = "edited"
        b.upsert(by)
        let c = try open()
        XCTAssertNil(c.items.first { $0.id == x.id }, "deleted item came back")
        XCTAssertEqual(c.items.first { $0.id == y.id }?.notes, "edited")
        XCTAssertNil(b.items.first { $0.id == x.id })
    }

    // The unlocked app picks up a login saved elsewhere when it comes back to the front.
    func testReloadPicksUpOtherProcessWrite() throws {
        let a = try open(), b = try open()
        b.upsert(login("FromAutoFill"))
        XCTAssertFalse(a.items.contains { $0.title == "FromAutoFill" })
        a.reloadState()
        XCTAssertTrue(a.items.contains { $0.title == "FromAutoFill" })
    }

    // A setting changed in one process is not undone by another process's stale copy.
    func testSettingChangeSurvivesStaleWrite() throws {
        let a = try open(), b = try open()
        a.setAIEnabled(false)
        b.upsert(login("FromAutoFill"))
        let c = try open()
        XCTAssertFalse(c.payload.aiEnabled)
        XCTAssertTrue(c.items.contains { $0.title == "FromAutoFill" })
    }
}
