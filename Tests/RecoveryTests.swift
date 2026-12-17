import XCTest
@testable import Vault

/// Forgot master password: unlock with the recovery code, set a new master password, get a new code.
@MainActor
final class RecoveryTests: XCTestCase {
    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws { Lockout.reset(); VaultStore().eraseEverything() }

    func testRecoveryUnlockRequiresNewMasterAndNewCode() async throws {
        let s = VaultStore()
        let oldCode = try s.create(master: "old-test-master-pw", useBiometrics: false)
        s.finishSetup()
        s.upsert(VaultItem(kind: .login, title: "Kept", username: "u", password: "p", urls: ["kept.example"]))
        s.lock()

        let r = VaultStore()
        try r.unlock(recoveryCode: oldCode)
        XCTAssertEqual(r.state, .unlocked)
        XCTAssertTrue(r.needsNewMaster, "the vault stays behind the required step")
        let newCode = try await r.resetMasterAfterRecovery(new: "new-test-master-pw")
        XCTAssertNotEqual(newCode, oldCode)
        XCTAssertTrue(r.needsNewMaster, "still required until the new code is acknowledged")
        r.finishRecovery()
        XCTAssertFalse(r.needsNewMaster)
        r.lock()

        let c = VaultStore()
        XCTAssertThrowsError(try c.unlock(master: "old-test-master-pw"))
        XCTAssertThrowsError(try c.unlock(recoveryCode: oldCode))
        Lockout.reset()
        try c.unlock(master: "new-test-master-pw")
        XCTAssertFalse(c.needsNewMaster)
        XCTAssertEqual(c.items.map(\.title), ["Kept"])
        c.lock()
        try c.unlock(recoveryCode: newCode)
        XCTAssertTrue(c.needsNewMaster)
    }

    func testResetIsRefusedWithoutRecoveryUnlock() async throws {
        let s = VaultStore()
        _ = try s.create(master: "old-test-master-pw", useBiometrics: false)
        s.finishSetup()
        s.lock()
        try s.unlock(master: "old-test-master-pw")
        do { _ = try await s.resetMasterAfterRecovery(new: "sneaky-new-master"); XCTFail("reset allowed after a password unlock") } catch {}
    }

    func testChangeMasterAsync() async throws {
        let s = VaultStore()
        _ = try s.create(master: "old-test-master-pw", useBiometrics: false)
        s.finishSetup()
        do { try await s.changeMasterAsync(current: "wrong", new: "new-test-master-pw"); XCTFail() } catch {}
        try await s.changeMasterAsync(current: "old-test-master-pw", new: "new-test-master-pw")
        s.lock()
        XCTAssertThrowsError(try s.unlock(master: "old-test-master-pw"))
        Lockout.reset()
        XCTAssertNoThrow(try s.unlock(master: "new-test-master-pw"))
    }
}
