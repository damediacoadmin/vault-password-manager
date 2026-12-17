import XCTest
import CryptoKit
@testable import Vault

/// A breach check that cannot finish must fail, never look like "no breaches".
final class BreachTests: XCTestCase {
    private var saved = BreachCheck.fetchRange
    override func tearDown() { BreachCheck.fetchRange = saved }

    private func items() -> [VaultItem] {
        [VaultItem(kind: .login, title: "A", password: "breached-test-pw"), VaultItem(kind: .login, title: "B", password: "another-test-pw-9")]
    }

    func testOfflineCheckThrowsInsteadOfAllClear() async {
        BreachCheck.fetchRange = { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await BreachCheck.breachedIDs(items()); XCTFail("offline check returned a result") }
        catch { XCTAssertEqual(error.localizedDescription, "Could not check for breaches. Try again when you are online.") }
    }

    func testOneFailedLookupFailsTheWholeCheck() async {
        let bad = String(Insecure.SHA1.hash(data: Data("breached-test-pw".utf8)).map { String(format: "%02X", $0) }.joined().prefix(5))
        BreachCheck.fetchRange = { prefix in if prefix == bad { throw URLError(.timedOut) }; return "" }
        do { _ = try await BreachCheck.breachedIDs(items()); XCTFail("partial check returned a result") } catch {}
    }

    func testFindsBreachedPassword() async throws {
        let list = items()
        let hex = Insecure.SHA1.hash(data: Data("breached-test-pw".utf8)).map { String(format: "%02X", $0) }.joined()
        BreachCheck.fetchRange = { prefix in prefix == hex.prefix(5) ? "\(hex.dropFirst(5)):12\r\n0000000000000000000000000000000000A:0" : "" }
        let hits = try await BreachCheck.breachedIDs(list)
        XCTAssertEqual(hits, [list[0].id])
    }

    func testBreachChecksStartUndecided() {
        BreachSettings.choice = nil
        XCTAssertNil(BreachSettings.choice)
        BreachSettings.choice = false
        XCTAssertEqual(BreachSettings.choice, false)
        BreachSettings.choice = nil
    }
}
