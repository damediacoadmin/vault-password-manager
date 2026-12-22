import XCTest
import CryptoKit
@testable import Vault

final class VaultTests: XCTestCase {
    func testSaveIsTheSameOnEveryDevice() {
        var it = VaultItem(kind: .login, title: "", username: "me", password: "old-Pass-1-word")
        it.fields = [.init(label: "Note", value: ""), .init(label: "PIN", value: "1234")]
        it.collection = "  Work "
        let saved = VaultItem.finishedEdit(it, password: "new-Pass-2-word", websites: ["https://accounts.example.com/login", ""], apps: ["app:com.example"])
        XCTAssertEqual(saved.password, "new-Pass-2-word")
        XCTAssertEqual(saved.history.first?.password, "old-Pass-1-word", "the old password is kept in history")
        XCTAssertEqual(saved.title, "example.com", "an untitled login takes the site's name")
        XCTAssertTrue(saved.urls.contains("app:com.example"))
        XCTAssertEqual(saved.fields.map(\.label), ["PIN"], "empty fields are dropped")
        XCTAssertEqual(saved.collection, "Work")
    }

    func testCustomSyncServerAddress() {
        XCTAssertEqual(Sync.customServer("https://sync.example.com")?.absoluteString, "https://sync.example.com/vault-sync/v/")
        XCTAssertEqual(Sync.customServer(" https://example.com/vault-sync ")?.absoluteString, "https://example.com/vault-sync/v/")
        XCTAssertEqual(Sync.customServer("https://example.com/vault-sync/v/")?.absoluteString, "https://example.com/vault-sync/v/")
        for bad in ["http://example.com", "example.com", "https://localhost", "https://me:pw@example.com", "https://example.com/?x=1", "ftp://example.com", ""] {
            XCTAssertNil(Sync.customServer(bad), bad)
        }
    }

    func testTagsFilterAndSearch() {
        var a = VaultItem(kind: .login, title: "Airline"); a.collection = "Travel"; a.tags = VaultItem.tags(from: "family, #Points, family")
        var b = VaultItem(kind: .login, title: "Bank"); b.tags = ["travel"]
        let c = VaultItem(kind: .note, title: "Groceries")
        XCTAssertEqual(a.tags, ["family", "Points"], "split on commas, # dropped, repeats removed")
        XCTAssertEqual(a.labels, ["Travel", "family", "Points"])
        let index = HomeIndex([a, b, c], breached: [])
        XCTAssertEqual(index.collections, ["family", "Points", "Travel"], "travel and Travel shown once")
        XCTAssertEqual(Set(index.items(sort: .name, collection: "Travel", query: "").map(\.title)), ["Airline", "Bank"])
        XCTAssertEqual(index.items(sort: .name, collection: nil, query: "#poi").map(\.title), ["Airline"])
        XCTAssertEqual(index.items(sort: .name, collection: nil, query: "family").map(\.title), ["Airline"])
        XCTAssertNil(VaultItem.tags(from: " , ,"))
        let data = try! JSONEncoder().encode(a)
        XCTAssertEqual(try! JSONDecoder().decode(VaultItem.self, from: data).tags, ["family", "Points"])
    }

    func testTilesTellLookAlikeSitesApart() {
        XCTAssertEqual(Monogram.initials("GitHub"), "Gh")
        XCTAssertEqual(Monogram.initials("Gmail"), "Gm")
        XCTAssertEqual(Monogram.initials("Google Personal"), "GP")
        XCTAssertNotEqual(Monogram.initials("Google"), Monogram.initials("GoDaddy"))
        var a = VaultItem(kind: .login, title: "Google"); a.urls = ["https://google.com"]
        var b = VaultItem(kind: .login, title: "Gusto"); b.urls = ["https://gusto.com"]
        var c = VaultItem(kind: .login, title: "Google Work"); c.urls = ["https://accounts.google.com"]
        XCTAssertNotEqual(Monogram.dialSpot(a), Monogram.dialSpot(b))
        XCTAssertEqual(Monogram.dialSpot(a), Monogram.dialSpot(c), "same site, same spot")
        XCTAssertFalse(SiteIcons.fetchable("192.168.1.1"))
        XCTAssertFalse(SiteIcons.fetchable("printer.local"))
        XCTAssertFalse(SiteIcons.fetchable("localhost"))
        XCTAssertTrue(SiteIcons.fetchable("github.com"))
    }

    func testLockAfterChoiceSyncsNewestWins() {
        var a = VaultPayload(), b = VaultPayload()
        a.autoLockSeconds = 60; a.autoLockChanged = Date(timeIntervalSince1970: 1000)
        b.autoLockSeconds = 900; b.autoLockChanged = Date(timeIntervalSince1970: 2000)
        XCTAssertEqual(Sync.merge(a, b).autoLockSeconds, 900, "the newer choice from the other iPhone wins")
        XCTAssertEqual(Sync.merge(b, a).autoLockSeconds, 900, "and an older one does not undo it")
        var old = VaultPayload(); old.autoLockSeconds = 0   // from a build before this setting synced
        XCTAssertEqual(Sync.merge(b, old).autoLockSeconds, 900)
    }

    func testMasterPasswordRuleNeedsLengthAndStrength() {
        for weak in ["short-1", "aaaaaaaaaaaa", "password1234", "qwertyuiop12", "111111111111111"] {
            XCTAssertFalse(PasswordGenerator.masterOK(weak), weak)
            XCTAssertNotNil(PasswordGenerator.masterProblem(weak), weak)
        }
        for ok in ["tidal mango orbit lantern", "harbor-Tangle-7-orbit", "correcthorse", "Summer-Ridge-48!"] {
            XCTAssertTrue(PasswordGenerator.masterOK(ok), ok)
            XCTAssertNil(PasswordGenerator.masterProblem(ok), ok)
        }
    }

    func testTOTPMatchesRFC6238() {
        // RFC 6238 test secret "12345678901234567890", SHA1, 8 digits, T = 59s -> 94287082
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let t = TOTP("otpauth://totp/test?secret=\(secret)&digits=8")!
        XCTAssertEqual(t.code(at: Date(timeIntervalSince1970: 59)), "94287082")
        XCTAssertEqual(t.code(at: Date(timeIntervalSince1970: 1_111_111_109)), "07081804")
    }

    func testEnvelopeUnlocksOnlyWithRightSecrets() throws {
        let key = SymmetricKey(size: .bits256)
        let code = VaultCrypto.newRecoveryCode()
        let env = try VaultCrypto.makeEnvelope(vaultKey: key, master: "correct horse battery staple", recoveryCode: code)
        let k1 = try VaultCrypto.unwrap(env, master: "correct horse battery staple")
        XCTAssertEqual(k1.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })
        XCTAssertThrowsError(try VaultCrypto.unwrap(env, master: "Correct horse battery staple"))
        let k2 = try VaultCrypto.unwrap(env, recoveryCode: code.lowercased())
        XCTAssertEqual(k2.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })
        XCTAssertThrowsError(try VaultCrypto.unwrap(env, recoveryCode: VaultCrypto.newRecoveryCode()))
        let published = try JSONEncoder.vault.encode(RecoveryEnvelope(env))
        let publishedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: published) as? [String: Any])
        XCTAssertNil(publishedObject["passwordWrap"])
        XCTAssertNil(publishedObject["iterations"])
        let recoveryOnly = try JSONDecoder.vault.decode(RecoveryEnvelope.self, from: published)
        let k3 = try VaultCrypto.unwrap(recoveryOnly, recoveryCode: code)
        XCTAssertEqual(k3.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })
        XCTAssertThrowsError(try VaultCrypto.unwrap(recoveryOnly, recoveryCode: VaultCrypto.newRecoveryCode()))
    }

    func testPayloadRoundTripAndTamperDetection() throws {
        let key = SymmetricKey(size: .bits256)
        var p = VaultPayload()
        p.items = [VaultItem(title: "GitHub", username: "me", password: "x-Y-1-z", urls: ["github.com"])]
        var sealed = try VaultCrypto.sealPayload(p, key: key)
        XCTAssertFalse(String(decoding: sealed, as: UTF8.self).contains("GitHub"))
        XCTAssertEqual(try VaultCrypto.openPayload(sealed, key: key).items.first?.password, "x-Y-1-z")
        sealed[sealed.count / 2] ^= 0x01
        XCTAssertThrowsError(try VaultCrypto.openPayload(sealed, key: key))
    }

    func testChromeLinkConfirmationCodeMatchesBrowser() {
        XCTAssertEqual(ChromeLink.confirmationCode(channel: "0123456789abcdef0123456789abcdef",
                                                    browserKey: Data(repeating: 1, count: 65),
                                                    senderKey: Data(repeating: 2, count: 65)), "84562284")
        XCTAssertEqual(ChromeLink.browserCode(.init(channel: "0123456789abcdef0123456789abcdef",
                                                     browserKey: Data(repeating: 1, count: 65))), "8DF5-A370-3885-9DE1")
    }

    func testDomainMatchingBlocksLookalikes() {
        XCTAssertTrue(Domain.matches(saved: "https://github.com/login", requested: "github.com"))
        XCTAssertTrue(Domain.matches(saved: "example.com", requested: "login.example.com"))
        XCTAssertFalse(Domain.matches(saved: "accounts.google.com", requested: "mail.google.com"))
        XCTAssertFalse(Domain.matches(saved: "alice.github.io", requested: "evil.github.io"))
        XCTAssertFalse(Domain.matches(saved: "alice.pages.dev", requested: "evil.pages.dev"))
        XCTAssertFalse(Domain.matches(saved: "https://example.com", requested: "http://example.com"))
        XCTAssertFalse(Domain.matches(saved: "github.com", requested: "github.com.evil.io"))
        XCTAssertFalse(Domain.matches(saved: "github.com", requested: "githuub.com"))
        XCTAssertFalse(Domain.matches(saved: "bank.co.uk", requested: "other.co.uk"))
    }

    func testCSVHandlesQuotesCommasAndNewlines() {
        let rows = CSV.parse("\u{FEFF}a,b,c\r\n\"x, y\",\"he said \"\"hi\"\"\",\"line1\nline2\"\n")
        XCTAssertEqual(rows, [["a", "b", "c"], ["x, y", "he said \"hi\"", "line1\nline2"]])
    }

    func testDashlaneCredentialsCSV() throws {
        let csv = "username,username2,username3,title,password,note,url,category,otpUrl\n" +
            "dave@example.com,,,GitHub,pa\"ss,,https://github.com,Work,otpauth://totp/GitHub?secret=JBSWY3DPEHPK3PXP\n"
        let r = try DashlaneImport.read(data: Data(csv.utf8), filename: "credentials.csv")
        XCTAssertEqual(r.items.count, 1)
        let it = r.items[0]
        XCTAssertEqual(it.kind, .login)
        XCTAssertEqual(it.username, "dave@example.com")
        XCTAssertEqual(it.primaryHost, "github.com")
        XCTAssertNotNil(TOTP(it.otp))
        XCTAssertEqual(it.collection, "Work")
    }

    func testDashlanePaymentsBecomeCardsAndBanks() throws {
        let csv = "type,account_name,account_holder,cc_number,code,expiration_month,expiration_year,routing_number,account_number,country,issuing_bank,note\n" +
            "payment_card,Visa Business,Dave,4111111111114021,123,04,2029,,,US,,\n" +
            "bank,Checking,Dave,,,,,021000021,000123456789,US,Chase,\n"
        let r = try DashlaneImport.read(data: Data(csv.utf8), filename: "payments.csv")
        XCTAssertEqual(r.count(.card), 1)
        XCTAssertEqual(r.count(.bank), 1)
        XCTAssertEqual(r.items.first { $0.kind == .card }?.subtitle, "Ending in 4021")
    }

    func testZipReaderInflates() throws {
        // A zip with one deflated entry "credentials.csv", built in memory with Apple's zlib.
        let zip = try XCTUnwrap(TestZip.make(name: "credentials.csv", text: "username,password,url,title\nme,secret-one,example.com,Example\n"))
        let r = try DashlaneImport.read(data: zip, filename: "export.zip")
        XCTAssertEqual(r.items.first?.password, "secret-one")
    }

    func testZipRejectsOversizedExpandedEntry() throws {
        // About 16 KiB on disk, over 16 MiB when expanded.
        let zip = try XCTUnwrap(TestZip.make(name: "credentials.csv", text: String(repeating: "a", count: 16 * 1024 * 1024 + 1)))
        XCTAssertThrowsError(try Zip.entries(zip))
    }

    func testZipRejectsTruncatedCentralDirectoryName() throws {
        var zip = try XCTUnwrap(TestZip.make(name: "credentials.csv", text: "username,password,url\nme,one,example.test\n"))
        let central = try XCTUnwrap(zip.range(of: Data([0x50, 0x4B, 0x01, 0x02]))?.lowerBound)
        zip[central + 28] = 0xff
        zip[central + 29] = 0xff
        XCTAssertThrowsError(try Zip.entries(zip))
    }

    func testPasskeySignaturesVerify() throws {
        let pk = WebAuthn.newPasskey(rpID: "example.com", userName: "dave", userHandle: Data([1, 2, 3]))
        let hash = Data(SHA256.hash(data: Data("client-data".utf8)))
        let a = try WebAuthn.assert(pk, clientDataHash: hash)
        XCTAssertEqual(a.authData.prefix(32), WebAuthn.rpIDHash("example.com"))
        XCTAssertEqual(a.authData[32] & 0x05, 0x05)   // user present + verified
        let pub = try P256.Signing.PrivateKey(rawRepresentation: pk.privateKey).publicKey
        XCTAssertTrue(pub.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: a.signature), for: a.authData + hash))
        let att = try WebAuthn.attestationObject(for: pk)
        XCTAssertTrue(att.range(of: Data("none".utf8)) != nil)
        XCTAssertTrue(att.range(of: pk.credentialID) != nil)
    }

    @MainActor func testSyncMergeNewestWinsAndDeletesStick() {
        let t0 = Date().addingTimeInterval(-2000), t1 = Date().addingTimeInterval(-1000)
        var a = VaultPayload(), b = VaultPayload()
        let shared = UUID(), gone = UUID()
        a.items = [VaultItem(id: shared, title: "Old", modified: t0), VaultItem(id: gone, title: "Gone", modified: t0)]
        b.items = [VaultItem(id: shared, title: "New", modified: t1), VaultItem(title: "Only B", modified: t0)]
        b.deleted = [gone.uuidString: t1]
        let m = Sync.merge(a, b)
        XCTAssertEqual(m.items.first { $0.id == shared }?.title, "New")
        XCTAssertNil(m.items.first { $0.id == gone })
        XCTAssertNotNil(m.items.first { $0.title == "Only B" })
        XCTAssertEqual(Sync.merge(b, a).items.count, m.items.count)
    }

    /// Live round trip against the Cloudflare sync service with a throwaway vault.
    @MainActor func testLiveSyncRoundTrip() async throws {
        let store = VaultStore()
        store.eraseEverything()
        _ = try store.create(master: "test-only-master-pw-1", useBiometrics: false)
        store.finishSetup()
        store.add([VaultItem(title: "Example", username: "u", password: "p-Q-7-r-S", urls: ["example.com"])])
        let sync = Sync(store: store)
        UserDefaults.standard.set(true, forKey: "syncEnabled"); sync.enabled = true
        await sync.syncNow()
        XCTAssertEqual(sync.status, "Up to date")
        let k = try XCTUnwrap(store.syncKey)
        let remote = try await Sync.getRemote(id: Sync.vaultID(k), token: Sync.token(k))
        let p = try VaultCrypto.openPayload(try XCTUnwrap(remote).payload, key: k)
        XCTAssertEqual(p.items.first?.title, "Example")
        // A wrong key cannot read it.
        let other = SymmetricKey(size: .bits256)
        let denied = try? await Sync.getRemote(id: Sync.vaultID(k), token: Sync.token(other))
        XCTAssertNil(denied ?? nil)
        UserDefaults.standard.set(false, forKey: "syncEnabled")
        store.eraseEverything()
    }

    func testLockoutAfterFiveWrongTries() throws {
        Lockout.reset()
        for _ in 0..<4 { try Lockout.fail() }
        XCTAssertNoThrow(try Lockout.check())
        try Lockout.fail()
        XCTAssertThrowsError(try Lockout.check())
        Lockout.reset()
        XCTAssertNoThrow(try Lockout.check())
    }

    func testGeneratorStrength() {
        var w = PasswordGenerator.Options(); w.style = .words   // characters is the default now
        let words = PasswordGenerator.make(w)
        XCTAssertGreaterThanOrEqual(words.split(separator: "-").count, 5)
        XCTAssertNotEqual(PasswordGenerator.strength(words), .weak)
        var o = PasswordGenerator.Options(); o.style = .characters; o.length = 24
        let chars = PasswordGenerator.make(o)
        XCTAssertEqual(chars.count, 24)
        XCTAssertEqual(PasswordGenerator.strength("password123"), .weak)
    }
}

/// Builds a minimal one-entry ZIP (deflate) for tests.
enum TestZip {
    static func make(name: String, text: String) -> Data? {
        let raw = Data(text.utf8)
        var dst = Data(count: raw.count + 64)
        let n = dst.withUnsafeMutableBytes { d in raw.withUnsafeBytes { s in
            compression_encode_buffer(d.bindMemory(to: UInt8.self).baseAddress!, raw.count + 64,
                                      s.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB) } }
        guard n > 0 else { return nil }
        let comp = dst.prefix(n)
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func le32(_ v: Int) -> Data { le16(v & 0xffff) + le16(v >> 16 & 0xffff) }
        let nameData = Data(name.utf8)
        var z = Data()
        let local: [Data] = [le32(0x04034B50), le16(20), le16(0), le16(8), le16(0), le16(0), le32(0),
                             le32(comp.count), le32(raw.count), le16(nameData.count), le16(0), nameData, Data(comp)]
        local.forEach { z.append($0) }
        let cd = z.count
        let central: [Data] = [le32(0x02014B50), le16(20), le16(20), le16(0), le16(8), le16(0), le16(0), le32(0),
                               le32(comp.count), le32(raw.count), le16(nameData.count), le16(0), le16(0), le16(0), le16(0),
                               le32(0), le32(0), nameData]
        central.forEach { z.append($0) }
        let cdSize = z.count - cd
        let end: [Data] = [le32(0x06054B50), le16(0), le16(0), le16(1), le16(1), le32(cdSize), le32(cd), le16(0)]
        end.forEach { z.append($0) }
        return z
    }
}

import Compression

final class RecoveryCodeTests: XCTestCase {
    func testFormatAndAlphabet() {
        let allowed = Set(VaultCrypto.recoveryAlphabet)
        XCTAssertEqual(allowed.count, 31)
        for _ in 0..<200 {
            let c = VaultCrypto.newRecoveryCode()
            let groups = c.split(separator: "-")
            XCTAssertEqual(groups.count, 6)
            XCTAssertTrue(groups.allSatisfy { $0.count == 5 })
            XCTAssertTrue(c.replacingOccurrences(of: "-", with: "").allSatisfy { allowed.contains($0) })
        }
    }

    /// With modulo bias the first 8 symbols would come up about 9/8 as often as the rest
    /// (a gap of about 12 percent). Unbiased, the two groups match within sampling noise.
    func testNoModuloBias() {
        var counts = [Character: Int]()
        for _ in 0..<4000 { for ch in VaultCrypto.newRecoveryCode() where ch != "-" { counts[ch, default: 0] += 1 } }
        let a = VaultCrypto.recoveryAlphabet
        let first = Double(a.prefix(8).map { counts[$0] ?? 0 }.reduce(0, +)) / 8
        let rest = Double(a.dropFirst(8).map { counts[$0] ?? 0 }.reduce(0, +)) / Double(a.count - 8)
        XCTAssertLessThan(abs(first / rest - 1), 0.04, "first symbols are over-represented")
    }
}
