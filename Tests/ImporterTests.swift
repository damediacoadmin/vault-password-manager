import XCTest
@testable import Vault

/// Every importer against a synthetic export in Tests/Fixtures (made-up accounts, no real data).
final class ImporterTests: XCTestCase {
    private func fixture(_ name: String) throws -> DashlaneImport.Result {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
        return try DashlaneImport.read(data: Data(contentsOf: url), filename: name)
    }

    func testHeaderDetection() {
        XCTAssertEqual(DashlaneImport.source(header: ["folder", "favorite", "type", "name", "notes", "fields", "reprompt", "login_uri", "login_username", "login_password", "login_totp"]), .bitwarden)
        XCTAssertEqual(DashlaneImport.source(header: ["url", "username", "password", "totp", "extra", "name", "grouping", "fav"]), .lastPass)
        XCTAssertEqual(DashlaneImport.source(header: ["title", "url", "username", "password", "otpauth", "favorite", "archived", "tags", "notes"]), .onePassword)
        XCTAssertEqual(DashlaneImport.source(header: ["title", "url", "username", "password", "notes", "otpauth"]), .apple)
        XCTAssertEqual(DashlaneImport.source(header: ["name", "url", "username", "password", "note"]), .chrome)
        XCTAssertEqual(DashlaneImport.source(header: ["username", "username2", "username3", "title", "password", "note", "url", "category", "otpurl"]), .dashlane)
    }

    func testOnePasswordCSV() throws {
        let r = try fixture("1password.csv")
        XCTAssertEqual(r.source, "1Password")
        XCTAssertEqual(r.items.count, 2)
        let mail = try XCTUnwrap(r.items.first { $0.kind == .login })
        XCTAssertEqual(mail.password, "correct horse, battery")
        XCTAssertEqual(mail.username, "sam@example.com")
        XCTAssertEqual(mail.collection, "Personal")
        XCTAssertTrue(mail.favorite)
        XCTAssertNotNil(TOTP(mail.otp))
        XCTAssertEqual(r.items.first { $0.kind == .note }?.notes, "router in the hall")
    }

    func testBitwardenCSV() throws {
        let r = try fixture("bitwarden.csv")
        XCTAssertEqual(r.source, "Bitwarden")
        let git = try XCTUnwrap(r.items.first { $0.kind == .login })
        XCTAssertEqual(git.urls, ["https://git.example.com", "https://example.com"])
        XCTAssertEqual(git.collection, "Work")
        XCTAssertTrue(git.favorite)
        XCTAssertEqual(git.fields.map(\.label), ["Recovery email", "PIN"])
        XCTAssertEqual(r.items.first { $0.kind == .note }?.notes, "4321 then enter")
    }

    func testBitwardenJSON() throws {
        let r = try fixture("bitwarden.json")
        XCTAssertEqual(r.source, "Bitwarden")
        XCTAssertEqual(r.items.count, 4)
        XCTAssertEqual(r.skipped, 1, "the empty login")
        let bank = try XCTUnwrap(r.items.first { $0.kind == .login })
        XCTAssertEqual(bank.collection, "Banking")
        XCTAssertEqual(bank.primaryHost, "bank.example.com")
        XCTAssertEqual(bank.fields.first?.secret, true, "hidden custom field stays secret")
        let card = try XCTUnwrap(r.items.first { $0.kind == .card })
        XCTAssertEqual(card.fields.first { $0.label == "Number" }?.secret, true)
        XCTAssertEqual(r.items.first { $0.kind == .identity }?.fields.first { $0.label == "Passport number" }?.secret, true)
    }

    func testEncryptedBitwardenJSONIsRefused() {
        let json = #"{"encrypted":true,"encKeyValidation_DO_NOT_EDIT":"x","items":[]}"#
        XCTAssertThrowsError(try DashlaneImport.read(data: Data(json.utf8), filename: "bitwarden.json")) {
            XCTAssertEqual($0 as? DashlaneImport.ImportError, .encrypted)
        }
    }

    func testLastPassCSV() throws {
        let r = try fixture("lastpass.csv")
        XCTAssertEqual(r.source, "LastPass")
        let shop = try XCTUnwrap(r.items.first { $0.kind == .login })
        XCTAssertEqual(shop.title, "Example Shop")
        XCTAssertEqual(shop.notes, "likes blue")
        XCTAssertEqual(shop.collection, "Shopping")
        let note = try XCTUnwrap(r.items.first { $0.kind == .note })
        XCTAssertEqual(note.title, "Home wifi")
        XCTAssertTrue(note.urls.isEmpty, "http://sn is LastPass's marker for a secure note, not a website")
    }

    func testChromeCSV() throws {
        let r = try fixture("chrome.csv")
        XCTAssertEqual(r.source, "Chrome")
        XCTAssertEqual(r.items.count, 2)
        XCTAssertEqual(r.items[1].title, "example.net", "an empty name falls back to the site")
        XCTAssertEqual(r.items[1].notes, "old account")
    }

    func testApplePasswordsCSV() throws {
        let r = try fixture("apple.csv")
        XCTAssertEqual(r.source, "Apple Passwords")
        XCTAssertEqual(r.items.first?.password, "cloud-pass-6")
        XCTAssertNotNil(TOTP(r.items.first?.otp ?? ""))
    }

    func testDashlaneStillDetected() throws {
        XCTAssertEqual(try fixture("dashlane-credentials.csv").source, "Dashlane")
    }

    // MARK: Duplicates

    func testExactDuplicatesAreSkipped() throws {
        let existing = try fixture("dashlane-credentials.csv").items
        let incoming = try fixture("1password.csv").items     // same mail login, plus a one-time code and a note
        let plan = ImportPlan.make(incoming, existing: existing)
        XCTAssertEqual(plan.new.count, 1, "only the note is new")
        XCTAssertEqual(plan.updated.count, 1, "the login gains the one-time code it lacked")
        XCTAssertFalse(plan.updated[0].otp.isEmpty)
        XCTAssertEqual(plan.updated[0].password, existing[0].password)
        XCTAssertEqual(plan.updated[0].notes, "first line", "an empty note is filled in")
        XCTAssertEqual(plan.updated[0].id, existing[0].id)

        let again = ImportPlan.make(incoming, existing: plan.updated + plan.new)
        XCTAssertEqual(again.total, 0)
        XCTAssertEqual(again.skipped, 2)
    }

    func testDifferentPasswordIsKeptNotOverwritten() {
        let mine = VaultItem(title: "Shop", username: "sam", password: "new-one", urls: ["https://shop.example.com"])
        let old = VaultItem(title: "Shop", username: "sam", password: "old-one", urls: ["shop.example.com"])
        let plan = ImportPlan.make([old], existing: [mine])
        XCTAssertEqual(plan.new.count, 1)
        XCTAssertEqual(plan.differentPassword, 1)
        XCTAssertTrue(plan.updated.isEmpty)
    }

    func testDuplicatesInsideOneFileAreSkipped() {
        let a = VaultItem(title: "Shop", username: "sam", password: "p", urls: ["shop.example.com"])
        var b = a; b.id = UUID()
        let plan = ImportPlan.make([a, b], existing: [])
        XCTAssertEqual(plan.new.count, 1)
        XCTAssertEqual(plan.skipped, 1)
    }

    @MainActor func testStoreAppliesPlan() throws {
        Lockout.reset(); VaultStore().eraseEverything()
        defer { Lockout.reset(); VaultStore().eraseEverything() }
        let store = VaultStore()
        _ = try store.create(master: "test-only-import-pw", useBiometrics: false)
        store.finishSetup()
        store.add([VaultItem(title: "Shop", username: "sam", password: "p", urls: ["shop.example.com"])])
        var incoming = VaultItem(title: "Shop", username: "sam", password: "p", urls: ["shop.example.com"], otp: "JBSWY3DPEHPK3PXP")
        incoming.id = UUID()
        store.apply(ImportPlan.make([incoming, VaultItem(kind: .note, title: "N", notes: "x")], existing: store.payload.items))
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.items.first { $0.kind == .login }?.otp, "JBSWY3DPEHPK3PXP")
    }
}

/// Google Authenticator "Transfer accounts" links: the hand-written protobuf reader.
final class OTPMigrationTests: XCTestCase {
    private func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        repeat { var b = UInt8(v & 0x7f); v >>= 7; if v > 0 { b |= 0x80 }; out.append(b) } while v > 0
        return out
    }
    private func field(_ n: Int, _ bytes: [UInt8]) -> [UInt8] { varint(UInt64(n << 3 | 2)) + varint(UInt64(bytes.count)) + bytes }
    private func field(_ n: Int, int v: UInt64) -> [UInt8] { varint(UInt64(n << 3)) + varint(v) }

    private func otp(secret: [UInt8], name: String, issuer: String, algorithm: UInt64 = 1, digits: UInt64 = 1, type: UInt64 = 2) -> [UInt8] {
        field(1, secret) + field(2, Array(name.utf8)) + field(3, Array(issuer.utf8))
            + field(4, int: algorithm) + field(5, int: digits) + field(6, int: type)
    }

    private func link(_ payload: [UInt8]) -> String {
        let b64 = Data(payload).base64EncodedString()
        var c = URLComponents(string: "otpauth-migration://offline")!
        c.queryItems = [URLQueryItem(name: "data", value: b64)]
        return c.string!
    }

    // "Hello!\u{DE}\u{AD}\u{BE}\u{EF}" is the RFC 4648 friendly secret JBSWY3DPEHPK3PXP.
    private let secret: [UInt8] = [0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x21, 0xde, 0xad, 0xbe, 0xef]

    func testReadsAccountsAndSkipsUnknownFields() throws {
        let payload = field(1, otp(secret: secret, name: "Example:sam@example.com", issuer: "Example"))
            + field(1, otp(secret: [1, 2, 3, 4, 5], name: "pat", issuer: "", algorithm: 2, digits: 2))
            + field(2, int: 1) + field(3, int: 1) + field(4, int: 0) + field(5, int: 12345)     // version, batch fields
        let accounts = try OTPMigration.parse(link(payload))
        XCTAssertEqual(accounts.count, 2)
        XCTAssertEqual(accounts[0].name, "sam@example.com")
        XCTAssertEqual(accounts[0].issuer, "Example")
        let url = try XCTUnwrap(accounts[0].otpauthURL)
        XCTAssertTrue(url.contains("secret=JBSWY3DPEHPK3PXP"))
        XCTAssertEqual(TOTP(url)?.secret, Data(secret))
        let second = try XCTUnwrap(TOTP(try XCTUnwrap(accounts[1].otpauthURL)))
        XCTAssertEqual(second.digits, 8)
        XCTAssertEqual(second.algorithm, .sha256)
    }

    func testCounterBasedCodesAreSkippedOnImport() throws {
        let payload = field(1, otp(secret: secret, name: "a", issuer: "A")) + field(1, otp(secret: secret, name: "b", issuer: "B", type: 1))
        let r = try DashlaneImport.read(data: Data(link(payload).utf8), filename: "Google Authenticator")
        XCTAssertEqual(r.source, "Google Authenticator")
        XCTAssertEqual(r.items.count, 1)
        XCTAssertEqual(r.skipped, 1)
        XCTAssertEqual(r.items[0].title, "A")
        XCTAssertEqual(r.items[0].username, "a")
    }

    func testBadDataThrows() {
        XCTAssertThrowsError(try OTPMigration.parse("otpauth-migration://offline?data=CgX%2F"))            // length runs past the end
        XCTAssertThrowsError(try OTPMigration.parse("otpauth://totp/x?secret=AAAA"))
        XCTAssertThrowsError(try OTPMigration.payload(Data([0x0a, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01])))
    }

    func testBase32MatchesRFC4648() {
        XCTAssertEqual(Base32.encode(Data("foobar".utf8)), "MZXW6YTBOI")
        XCTAssertEqual(Base32.encode(Data(secret)), "JBSWY3DPEHPK3PXP")
    }
}
