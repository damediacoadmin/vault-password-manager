import XCTest
@testable import Vault

/// Changing or resetting the master password stamps the synced vault, so a linked Chrome drops its
/// copy of the old master-password wrap.
@MainActor
final class MasterStampTests: XCTestCase {
    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws { Lockout.reset(); VaultStore().eraseEverything() }

    func testChangeMasterStampsTheVault() async throws {
        let s = VaultStore()
        let code = try s.create(master: "stamp-test-master-1", useBiometrics: false)
        s.finishSetup()
        XCTAssertNil(s.payload.masterChanged)
        try await s.changeMasterAsync(current: "stamp-test-master-1", new: "stamp-test-master-2")
        let first = try XCTUnwrap(s.payload.masterChanged)
        s.lock()

        let r = VaultStore()
        try r.unlock(master: "stamp-test-master-2")
        XCTAssertEqual(try XCTUnwrap(r.payload.masterChanged).timeIntervalSince1970, first.timeIntervalSince1970, accuracy: 0.001,
                       "the stamp is saved with the vault")
        r.lock()
        try r.unlock(recoveryCode: code)
        _ = try await r.resetMasterAfterRecovery(new: "stamp-test-master-3")
        r.finishRecovery()
        XCTAssertGreaterThan(try XCTUnwrap(r.payload.masterChanged), first, "a reset after recovery stamps it again")
    }

    func testNewestStampWinsInMerge() {
        var a = VaultPayload(), b = VaultPayload()
        a.masterChanged = Date(timeIntervalSince1970: 100)
        b.masterChanged = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(Sync.merge(a, b).masterChanged, b.masterChanged)
        XCTAssertEqual(Sync.merge(b, a).masterChanged, b.masterChanged)
        XCTAssertEqual(Sync.merge(VaultPayload(), a).masterChanged, a.masterChanged)
    }
}
