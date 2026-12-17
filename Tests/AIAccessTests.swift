import XCTest
@testable import Vault

/// AI access is opt-in, and the newest choice made on any device syncs to the others.
@MainActor
final class AIAccessTests: XCTestCase {
    func testNewVaultHasAIAccessOff() {
        XCTAssertFalse(VaultPayload().aiEnabled)
        XCTAssertNil(VaultPayload().aiEnabledChanged)
    }

    func testNewestAIChoiceSyncsBothWays() {
        var mac = VaultPayload(), phone = VaultPayload()
        mac.aiEnabled = true; mac.aiEnabledChanged = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(Sync.merge(phone, mac).aiEnabled, "turning it on reaches a device that never changed it")
        XCTAssertTrue(Sync.merge(mac, phone).aiEnabled)

        phone.aiEnabled = false; phone.aiEnabledChanged = Date(timeIntervalSince1970: 2_000)
        XCTAssertFalse(Sync.merge(mac, phone).aiEnabled, "a newer off wins")
        XCTAssertFalse(Sync.merge(phone, mac).aiEnabled)
    }

    func testLegacyPayloadWithoutStampKeepsItsValue() throws {
        // Vaults saved before the stamp existed carry aiEnabled only.
        let old = #"{"version":1,"items":[],"aiLog":[],"aiEnabled":true,"autoLockSeconds":60}"#
        let p = try JSONDecoder.vault.decode(VaultPayload.self, from: Data(old.utf8))
        XCTAssertTrue(p.aiEnabled)
        XCTAssertNil(p.aiEnabledChanged)
        var newer = VaultPayload(); newer.aiEnabled = false; newer.aiEnabledChanged = Date()
        XCTAssertFalse(Sync.merge(p, newer).aiEnabled)
    }

    func testLocalChangeSurvivesConcurrentWrite() {
        var base = VaultPayload(); base.aiEnabled = true
        var mine = base; mine.aiEnabled = false; mine.aiEnabledChanged = Date()
        let stored = base
        XCTAssertFalse(VaultStore.mergeLocal(stored: stored, mine: mine, base: base).aiEnabled)
    }

    func testRevealedEventsSayPasswordShown() {
        let e = AIEvent(client: "Claude Code", site: "example.com", reason: "", result: .allowedOnce, revealed: true)
        XCTAssertEqual(e.resultText, "Password shown")
        XCTAssertEqual(AIEvent(client: "c", site: "s", reason: "", result: .allowedOnce).resultText, "Allowed once")
    }
}
