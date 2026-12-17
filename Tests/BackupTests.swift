import XCTest
import CryptoKit
@testable import Vault

/// Encrypted backup and restore, and the unencrypted export formats.
@MainActor
final class BackupTests: XCTestCase {
    private let master = "test-only-backup-pw"

    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws { Lockout.reset(); VaultStore().eraseEverything() }

    private func seeded() throws -> (VaultStore, String) {
        let s = VaultStore()
        let code = try s.create(master: master, useBiometrics: false)
        s.finishSetup()
        var login = VaultItem(kind: .login, title: "GitHub", username: "me", password: "p-1-q-2",
                              urls: ["github.com", "gist.github.com", "app:com.github.app"], otp: "otpauth://totp/GitHub?secret=JBSWY3DPEHPK3PXP")
        login.passkeys = [WebAuthn.newPasskey(rpID: "github.com", userName: "me", userHandle: Data([7, 7]))]
        s.add([login,
               VaultItem(kind: .card, title: "Visa", fields: [.init(label: "Number", value: "4111111111111111", secret: true)]),
               VaultItem(kind: .note, title: "Note", notes: "line1\nline2")])
        return (s, code)
    }

    func testBackupRestoresEveryItemOnErasedVault() async throws {
        let (s, _) = try seeded()
        let before = s.payload.items
        let data = try s.makeBackup()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("p-1-q-2"), "backup must be encrypted")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("JBSWY3DPEHPK3PXP"))
        s.eraseEverything()

        let r = VaultStore()
        XCTAssertEqual(r.state, .empty)
        let n = try await r.restoreBackup(data, secret: master)
        XCTAssertEqual(n, 3)
        XCTAssertEqual(r.state, .unlocked)
        XCTAssertFalse(r.needsNewMaster)
        // Compare as stored (dates are kept to the precision the vault file uses).
        let enc = JSONEncoder.vault; enc.outputFormatting = .sortedKeys
        let stored = try JSONDecoder.vault.decode([VaultItem].self, from: enc.encode(before))
        XCTAssertEqual(String(decoding: try enc.encode(r.items), as: UTF8.self), String(decoding: try enc.encode(stored), as: UTF8.self),
                       "every item, TOTP secret and passkey comes back unchanged")
        let pk = try XCTUnwrap(r.items.first { $0.title == "GitHub" }?.passkeys?.first)
        XCTAssertEqual(pk.privateKey, before.first { $0.title == "GitHub" }?.passkeys?.first?.privateKey)
        r.lock()
        XCTAssertNoThrow(try VaultStore().unlock(master: master), "the restored vault opens with the backup's master password")
    }

    func testRestoreWithRecoveryCodeRequiresNewMaster() async throws {
        let (s, code) = try seeded()
        let data = try s.makeBackup()
        s.eraseEverything()
        let r = VaultStore()
        try await r.restoreBackup(data, secret: code)
        XCTAssertTrue(r.needsNewMaster)
    }

    func testRestoreWithWrongSecretFails() async throws {
        let (s, _) = try seeded()
        let data = try s.makeBackup()
        s.eraseEverything()
        let r = VaultStore()
        do { try await r.restoreBackup(data, secret: "not-the-password"); XCTFail("wrong password restored") }
        catch { XCTAssertEqual(error.localizedDescription, VaultBackup.BackupError.wrongSecret.localizedDescription) }
        XCTAssertEqual(r.state, .empty)
        do { try await r.restoreBackup(Data("{}".utf8), secret: master); XCTFail() } catch {}
    }

    func testMergeRestoreDoesNotDuplicate() async throws {
        let (s, _) = try seeded()
        let data = try s.makeBackup()
        s.upsert(VaultItem(kind: .login, title: "Added later", username: "u", password: "x"))
        var edited = try XCTUnwrap(s.items.first { $0.title == "Note" })
        edited.notes = "edited after backup"
        s.upsert(edited)
        try await s.restoreBackup(data, secret: master)
        XCTAssertEqual(s.items.count, 4)
        XCTAssertEqual(Set(s.items.map(\.id)).count, 4)
        XCTAssertEqual(s.items.first { $0.title == "Note" }?.notes, "edited after backup", "newer edit wins over the backup")
        try await s.restoreBackup(data, secret: master)
        XCTAssertEqual(s.items.count, 4)
    }

    func testCSVExportColumnsAndQuoting() throws {
        var p = VaultPayload()
        p.items = [VaultItem(kind: .login, title: "Site, \"A\"", username: "=cmd", password: "pw", urls: ["a.example", "b.example", "app:x.y"], otp: "SECRET"),
                   VaultItem(kind: .card, title: "Card")]
        let rows = CSV.parse(String(decoding: PlainExport.csv(p), as: UTF8.self))
        XCTAssertEqual(rows.first, ["name", "url", "username", "password", "note", "totp"])
        XCTAssertEqual(rows.count, 2, "cards are not in the logins CSV")
        XCTAssertEqual(rows[1], ["Site, \"A\"", "a.example", "'=cmd", "pw", "Other websites: b.example", "SECRET"])
        let json = try PlainExport.json(p)
        XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("Card"))
    }
}
