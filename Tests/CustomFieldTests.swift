import XCTest
@testable import Vault

/// Custom fields on any item, and reading payloads saved by older versions or by Chrome.
final class CustomFieldTests: XCTestCase {
    private let id = "6F1C2E4A-0B3D-4C5E-9F8A-1B2C3D4E5F60"

    func testOldPayloadWithoutNewerKeysStillOpens() throws {
        // An early item: no fields, passkeys, trashed, lastUsed, history or aiAllowed keys.
        let json = #"{"id":"\#(id)","kind":"login","title":"Old","username":"u","password":"p","urls":["example.com"],"otp":"","notes":"","collection":"","favorite":false,"created":1700000000,"modified":1700000100,"passwordChanged":1700000000}"#
        let it = try JSONDecoder.vault.decode(VaultItem.self, from: Data(json.utf8))
        XCTAssertEqual(it.id.uuidString, id)
        XCTAssertTrue(it.fields.isEmpty)
        XCTAssertTrue(it.aiAllowed, "logins stay allowed for the assistant by default, as before")
        XCTAssertNil(it.trashed)
        XCTAssertEqual(it.modified.timeIntervalSince1970, 1_700_000_100)
    }

    func testFieldWithoutIdOrSecretFlag() throws {
        let json = #"{"id":"\#(id)","kind":"card","title":"Card","fields":[{"label":"Number","value":"4111"}]}"#
        let it = try JSONDecoder.vault.decode(VaultItem.self, from: Data(json.utf8))
        XCTAssertEqual(it.fields.first?.value, "4111")
        XCTAssertEqual(it.fields.first?.secret, false)
    }

    func testUnknownKeysFromANewerVersionAreIgnored() throws {
        let json = #"{"id":"\#(id)","kind":"note","title":"N","notes":"x","someFutureKey":{"a":1},"fields":[{"id":"\#(id)","label":"L","value":"v","secret":true,"future":2}]}"#
        let it = try JSONDecoder.vault.decode(VaultItem.self, from: Data(json.utf8))
        XCTAssertEqual(it.fields.first?.secret, true)
    }

    func testItemWithoutIdIsRejected() {
        let json = #"{"kind":"login","title":"No id"}"#
        XCTAssertThrowsError(try JSONDecoder.vault.decode(VaultItem.self, from: Data(json.utf8)), "a missing id would make a new item on every read")
    }

    func testSecretCustomFieldOnALoginRoundTrips() throws {
        var it = VaultItem(title: "Bank", username: "sam", password: "p", urls: ["bank.example.com"])
        it.fields = [.init(label: "Security answer", value: "blue", secret: true), .init(label: "Member number", value: "42")]
        let t = Date(timeIntervalSince1970: 1_700_000_000)   // whole seconds, so the dates compare exactly
        it.created = t; it.modified = t; it.passwordChanged = t
        let back = try JSONDecoder.vault.decode(VaultItem.self, from: JSONEncoder.vault.encode(it))
        XCTAssertEqual(back, it)
    }

    func testDraftKeepsNamedFieldsAndDropsEmptyOnes() {
        var it = VaultItem(title: "Site", username: "u", password: "p", urls: ["example.com"])
        it.fields = [.init(label: "PIN", value: "1234", secret: true), .init(label: "Blank", value: "")]
        let d = VaultItem.editDraft(it, password: "p", websites: ["example.com"], apps: [])
        XCTAssertEqual(d.fields.map(\.label), ["PIN"])
        XCTAssertTrue(d.fields[0].secret)
    }

    func testBuiltInLabels() {
        XCTAssertTrue(ItemKind.card.builtInLabels.contains("Security code"))
        XCTAssertTrue(ItemKind.login.builtInLabels.isEmpty, "every field on a login is a custom one")
    }
}
