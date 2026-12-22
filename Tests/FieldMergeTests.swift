import XCTest
import CryptoKit
@testable import Vault

final class FieldMergeTests: XCTestCase {
    let key = FieldMerge.fingerprintKey(vaultKey: SymmetricKey(size: .bits256))

    private func base() -> VaultItem {
        var it = VaultItem(kind: .login, title: "Bank", username: "me", password: "old-Pass-1-word", urls: ["bank.com"], notes: "")
        it.modified = Date(timeIntervalSince1970: 1_000)
        it.passwordChanged = it.modified
        return it
    }

    func testEditsToDifferentPartsBothSurvive() {
        let b = base()
        let fp = FieldMerge.fingerprint([b], key: key)[b.id]
        var phone = b; phone.setPassword("new-Pass-2-word"); phone.modified = Date(timeIntervalSince1970: 2_000)
        var mac = b; mac.notes = "PIN in safe"; mac.modified = Date(timeIntervalSince1970: 3_000)
        for merged in [FieldMerge.merge(phone, mac, base: fp, key: key), FieldMerge.merge(mac, phone, base: fp, key: key)] {
            XCTAssertEqual(merged.password, "new-Pass-2-word", "the iPhone's password change is kept")
            XCTAssertEqual(merged.notes, "PIN in safe", "and so is the Mac's note")
            XCTAssertEqual(merged.history.first?.password, "old-Pass-1-word")
            XCTAssertEqual(merged.modified, Date(timeIntervalSince1970: 3_000))
        }
    }

    func testSamePartChangedOnBothSidesNewerWins() {
        let b = base()
        let fp = FieldMerge.fingerprint([b], key: key)[b.id]
        var phone = b; phone.setPassword("phone-Pass-3"); phone.modified = Date(timeIntervalSince1970: 2_000)
        var mac = b; mac.setPassword("mac-Pass-4-word"); mac.modified = Date(timeIntervalSince1970: 3_000)
        let merged = FieldMerge.merge(phone, mac, base: fp, key: key)
        XCTAssertEqual(merged.password, "mac-Pass-4-word")
        XCTAssertTrue(merged.history.contains { $0.password == "phone-Pass-3" }, "the losing password is not lost: it is in history")
    }

    func testWithoutFingerprintBehavesLikeToday() {
        let b = base()
        var phone = b; phone.notes = "a"; phone.modified = Date(timeIntervalSince1970: 2_000)
        var mac = b; mac.title = "My Bank"; mac.modified = Date(timeIntervalSince1970: 3_000)
        XCTAssertEqual(FieldMerge.merge(phone, mac, base: nil, key: key), mac)
    }

    func testFingerprintRevealsNothingWithoutTheKey() {
        var a = base(); a.fields = [.init(label: "PIN", value: "1234", secret: true)]
        var b = a; b.fields[0].value = "1235"
        let other = FieldMerge.fingerprintKey(vaultKey: SymmetricKey(size: .bits256))
        XCTAssertNotEqual(FieldMerge.hash(a, .fields, key: key), FieldMerge.hash(b, .fields, key: key))
        XCTAssertNotEqual(FieldMerge.hash(a, .fields, key: key), FieldMerge.hash(a, .fields, key: other), "keyed per vault")
        XCTAssertEqual(FieldMerge.hash(a, .fields, key: key).count, 12)
    }
}
