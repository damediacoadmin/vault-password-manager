import XCTest
@testable import Vault

/// Erase removes the vault and everything that belonged to it on this device.
@MainActor
final class EraseTests: XCTestCase {
    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws { Lockout.reset(); VaultStore().eraseEverything() }

    func testEraseClearsSettingsCountersAndTraces() throws {
        let s = VaultStore()
        _ = try s.create(master: "erase-test-master-pw", useBiometrics: false)
        s.finishSetup()
        let d = UserDefaults.standard
        d.set(true, forKey: Sync.enabledKey); d.set("device-1", forKey: Sync.deviceIDKey); d.set(7, forKey: Sync.versionKey)
        var o = PasswordGenerator.Options(); o.length = 33; PasswordGenerator.saved = o
        try VaultKeychain.write("afTrace", Data("trace".utf8))
        try VaultKeychain.write("lastPick", Data("pick".utf8))
        try Lockout.fail()
        try VaultKeychain.writeCheckpoint(Data("checkpoint".utf8))

        s.eraseEverything()

        XCTAssertEqual(s.state, .empty)
        XCTAssertEqual(VaultKeychain.vaultPresence(), .missing)
        XCTAssertNil(d.object(forKey: Sync.enabledKey), "sync is off")
        XCTAssertNil(d.object(forKey: Sync.deviceIDKey))
        XCTAssertNil(d.object(forKey: Sync.versionKey))
        XCTAssertNotEqual(PasswordGenerator.saved.length, 33, "generator options are gone")
        XCTAssertNil(try VaultKeychain.read("afTrace"))
        XCTAssertNil(try VaultKeychain.read("lastPick"))
        XCTAssertNil(try VaultKeychain.read("lockout"), "wrong-try count is gone")
        XCTAssertNil(try VaultKeychain.readCheckpoint(), "sync checkpoint is gone")
    }
}

/// A site that lists your existing Vault passkey as excluded gets no second one.
@MainActor
final class ExcludedPasskeyTests: XCTestCase {
    override func setUp() async throws { VaultStore().eraseEverything() }
    override func tearDown() async throws { VaultStore().eraseEverything() }

    func testExcludedCredentialIsDetected() throws {
        let s = VaultStore()
        _ = try s.create(master: "passkey-test-master-pw", useBiometrics: false)
        s.finishSetup()
        let pk = WebAuthn.newPasskey(rpID: "example.com", userName: "dave", userHandle: Data([1, 2, 3]))
        s.addPasskey(pk)
        XCTAssertTrue(s.hasExcludedPasskey(rpID: "example.com", excluded: [Data([9]), pk.credentialID]))
        XCTAssertTrue(s.hasExcludedPasskey(rpID: "EXAMPLE.com", excluded: [pk.credentialID]))
        XCTAssertFalse(s.hasExcludedPasskey(rpID: "example.com", excluded: [Data([9])]))
        XCTAssertFalse(s.hasExcludedPasskey(rpID: "other.com", excluded: [pk.credentialID]), "only the same site")
        XCTAssertFalse(s.hasExcludedPasskey(rpID: "example.com", excluded: []))
    }
}

/// Removing one passkey keeps the login and the other passkeys.
@MainActor
final class PasskeyRemoveTests: XCTestCase {
    override func setUp() async throws { VaultStore().eraseEverything() }
    override func tearDown() async throws { VaultStore().eraseEverything() }

    func testRemoveOnePasskey() throws {
        let s = VaultStore()
        _ = try s.create(master: "passkey-remove-test-pw", useBiometrics: false)
        s.finishSetup()
        let a = WebAuthn.newPasskey(rpID: "example.com", userName: "dave", userHandle: Data([1]))
        let b = WebAuthn.newPasskey(rpID: "example.com", userName: "dave", userHandle: Data([2]))
        s.addPasskey(a); s.addPasskey(b)
        let item = try XCTUnwrap(s.items.first { $0.passkeys?.isEmpty == false })
        XCTAssertEqual(item.passkeys?.count, 2)
        s.removePasskey(a.credentialID, from: item.id)
        XCTAssertEqual(s.items.first { $0.id == item.id }?.passkeys?.map(\.credentialID), [b.credentialID])
        XCTAssertTrue(s.passkeys(for: "example.com").allSatisfy { $0.credentialID != a.credentialID })
        s.removePasskey(b.credentialID, from: item.id)
        XCTAssertNil(s.items.first { $0.id == item.id }?.passkeys, "no passkeys left")
        XCTAssertNotNil(s.items.first { $0.id == item.id }, "the item itself stays")
    }
}
