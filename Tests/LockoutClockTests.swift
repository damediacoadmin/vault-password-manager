import XCTest
@testable import Vault

/// The wrong-try wait cannot be skipped by changing the date and time.
@MainActor
final class LockoutClockTests: XCTestCase {
    private var wall = Date(timeIntervalSince1970: 2_000_000_000)
    private var mono: Double = 1_000
    private var boot = "boot-A"

    override func setUp() async throws {
        Lockout.reset()
        Lockout.wallNow = { [unowned self] in self.wall }
        Lockout.monoNow = { [unowned self] in self.mono }
        Lockout.bootID = { [unowned self] in self.boot }
    }

    override func tearDown() async throws {
        Lockout.reset()
        Lockout.wallNow = { Date() }
        Lockout.monoNow = { BootClock.seconds() }
        Lockout.bootID = { BootClock.sessionID }
    }

    private func failFive() throws { for _ in 0..<5 { try Lockout.fail() } }
    private var locked: Bool { (try? Lockout.check()) == nil }

    func testMovingTheClockForwardDoesNotUnlock() throws {
        try failFive()
        XCTAssertTrue(locked)
        wall += 3600 * 24          // date and time pushed a day ahead
        XCTAssertTrue(locked, "the boot clock has not moved")
        mono += 31
        XCTAssertFalse(locked)
    }

    func testMovingTheClockBackDoesNotExtendOnTheSameBoot() throws {
        try failFive()
        wall -= 3600
        mono += 31
        XCTAssertFalse(locked)
    }

    func testAfterRestartAClockSetBackStaysLocked() throws {
        try failFive()
        boot = "boot-B"; mono = 5       // restarted: the boot clock started over
        wall -= 3600                    // and the date was set back
        XCTAssertTrue(locked, "no time counts as passed")
        wall += 3600 + 31
        XCTAssertFalse(locked, "after a restart the wall clock is used")
    }

    func testRealBootClockTicks() {
        let a = BootClock.seconds()
        XCTAssertGreaterThan(a, 0)
        XCTAssertFalse(BootClock.sessionID.isEmpty)
    }
}

final class AutoLockLimitTests: XCTestCase {
    func testMacNeverBecomesEightHours() {
        XCTAssertEqual(AutoLockLimit.mac(nil), 900, "default 15 minutes")
        XCTAssertEqual(AutoLockLimit.mac(0), 8 * 3600, "the old Never")
        XCTAssertEqual(AutoLockLimit.mac(24 * 3600), 8 * 3600)
        XCTAssertEqual(AutoLockLimit.mac(3600), 3600)
    }
}
