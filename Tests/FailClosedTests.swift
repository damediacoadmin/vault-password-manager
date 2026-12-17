import XCTest
import CryptoKit
@testable import Vault

/// Password checks must refuse, not allow unlimited tries, when the wrong-try counter is unavailable.
@MainActor
final class FailClosedTests: XCTestCase {
    private let master = "test-only-fail-closed-pw"
    private var code = ""

    override func setUp() async throws {
        Lockout.reset()
        let s = VaultStore()
        s.eraseEverything()
        code = try s.create(master: master, useBiometrics: false)
        s.finishSetup()
        s.lock()
    }

    override func tearDown() async throws {
        #if DEBUG
        Lockout.failSavesForTesting = false
        #endif
        Lockout.reset()
        VaultStore().eraseEverything()
    }

    private func isLockoutUnavailable(_ e: Error) -> Bool {
        if case VaultError.lockoutUnavailable = e { return true }
        return false
    }

    func testAbsentCounterMeansZeroTries() throws {
        Lockout.reset()
        XCTAssertNoThrow(try Lockout.check())
        XCTAssertNoThrow(try VaultStore().unlock(master: master))
    }

    func testUnreadableCounterRefusesUnlock() throws {
        try VaultKeychain.write("lockout", Data("not json".utf8))
        XCTAssertThrowsError(try Lockout.check()) { XCTAssertTrue(self.isLockoutUnavailable($0)) }
        let s = VaultStore()
        XCTAssertThrowsError(try s.unlock(master: master)) { XCTAssertTrue(self.isLockoutUnavailable($0)) }
        XCTAssertNotEqual(s.state, .unlocked, "right password must still be refused while the counter is unreadable")
        XCTAssertThrowsError(try s.unlock(recoveryCode: code)) { XCTAssertTrue(self.isLockoutUnavailable($0)) }
    }

    func testUnwritableCounterRefusesEveryTry() throws {
        #if DEBUG
        Lockout.failSavesForTesting = true
        let s = VaultStore()
        for _ in 0..<10 {
            XCTAssertThrowsError(try s.unlock(master: "wrong guess")) { XCTAssertTrue(self.isLockoutUnavailable($0)) }
        }
        XCTAssertThrowsError(try s.unlock(master: master)) { XCTAssertTrue(self.isLockoutUnavailable($0)) }
        XCTAssertNotEqual(s.state, .unlocked)
        Lockout.failSavesForTesting = false
        XCTAssertNoThrow(try s.unlock(master: master))
        #endif
    }

    func testRecoveryCodeTriesAreLockedOut() throws {
        let s = VaultStore()
        for _ in 0..<5 { XCTAssertThrowsError(try s.unlock(recoveryCode: VaultCrypto.newRecoveryCode())) }
        XCTAssertThrowsError(try s.unlock(recoveryCode: code)) { XCTAssertTrue($0 is Lockout.LockedOut) }
        XCTAssertNotEqual(s.state, .unlocked)
    }

    func testChangeMasterCurrentPasswordTriesAreLockedOut() throws {
        let s = VaultStore()
        try s.unlock(master: master)
        for _ in 0..<5 { XCTAssertThrowsError(try s.changeMaster(current: "wrong", new: "new-test-pw-123")) }
        XCTAssertThrowsError(try s.changeMaster(current: master, new: "new-test-pw-123")) { XCTAssertTrue($0 is Lockout.LockedOut) }
        Lockout.reset()
        XCTAssertNoThrow(try s.changeMaster(current: master, new: "new-test-pw-123"))
    }

    func testKillingTheAppMidTryStillCounts() throws {
        // `begin()` counts the try before the password is checked.
        for _ in 0..<5 { try Lockout.begin() }
        XCTAssertThrowsError(try Lockout.check())
    }

    func testPBKDF2RejectsBadParametersInsteadOfZeroKey() {
        XCTAssertThrowsError(try VaultCrypto.pbkdf2("pw", salt: Data(), iterations: 1000))
        XCTAssertThrowsError(try VaultCrypto.pbkdf2("pw", salt: Data(repeating: 1, count: 16), iterations: 0))
        var env = try! VaultCrypto.makeEnvelope(vaultKey: SymmetricKey(size: .bits256), master: "pw-test", recoveryCode: VaultCrypto.newRecoveryCode())
        env.iterations = 0
        XCTAssertThrowsError(try VaultCrypto.unwrap(env, master: "pw-test")) {
            guard case VaultError.keyDerivation = $0 else { return XCTFail("expected keyDerivation, got \($0)") }
        }
        let k = try? VaultCrypto.pbkdf2("pw", salt: Data(repeating: 1, count: 16), iterations: 1000)
        XCTAssertNotEqual(k?.withUnsafeBytes { Data($0) }, Data(count: 32))
    }
}
