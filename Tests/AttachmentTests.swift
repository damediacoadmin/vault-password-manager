import XCTest
import CryptoKit
@testable import Vault

/// Sealed photos and files: zero-knowledge sealing, limits, sync through the local worker, removal
/// and expiry, backups, and erase.
@MainActor
final class AttachmentTests: XCTestCase {
    private let master = "test-only-files-master-3"

    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws {
        UserDefaults.standard.set(false, forKey: Sync.enabledKey)
        Lockout.reset(); VaultStore().eraseEverything()
    }

    private func store(_ items: [VaultItem] = [VaultItem(title: "Passport", notes: "scan")]) throws -> VaultStore {
        let s = VaultStore()
        _ = try s.create(master: master, useBiometrics: false)
        s.finishSetup()
        s.add(items)
        return s
    }

    private func bytes(_ n: Int, seed: UInt8 = 7) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

    func testSealOpenRoundTripAndTamperFails() throws {
        let plain = bytes(2_500_000)
        let (a, sealed) = try AttachmentCrypto.seal(plain, name: "scan.pdf", type: "com.adobe.pdf")
        XCTAssertEqual(a.chunks.count, 3)
        XCTAssertEqual(a.size, plain.count)
        let chunks = a.chunks.map { sealed[$0]! }
        XCTAssertEqual(try AttachmentCrypto.open(a, chunks: chunks), plain)
        // The server sees only ciphertext: no run of the plain file appears in a chunk.
        XCTAssertNil(chunks[0].range(of: plain.subdata(in: 1000..<1064)))
        // Reordered, swapped, cut or changed chunks all fail.
        XCTAssertThrowsError(try AttachmentCrypto.open(a, chunks: [chunks[1], chunks[0], chunks[2]]))
        XCTAssertThrowsError(try AttachmentCrypto.open(a, chunks: Array(chunks.prefix(2))))
        var bad = chunks[2]; bad[bad.count - 1] ^= 1
        XCTAssertThrowsError(try AttachmentCrypto.open(a, chunks: [chunks[0], chunks[1], bad]))
        let (other, otherSealed) = try AttachmentCrypto.seal(plain, name: "x", type: "public.data")
        XCTAssertThrowsError(try AttachmentCrypto.open(a, chunks: other.chunks.map { otherSealed[$0]! }), "another file's chunks never open")
        XCTAssertNotEqual(a.key, other.key, "every file has its own key")
    }

    func testLimitsAndNames() throws {
        XCTAssertThrowsError(try AttachmentCrypto.seal(Data(count: AttachmentLimits.file + 1), name: "big", type: "public.data")) {
            XCTAssertEqual($0 as? AttachmentError, .tooLarge)
        }
        XCTAssertEqual(AttachmentCrypto.cleanName("../../etc/passwd"), "file....etcpasswd", "no folders, no hidden name")
        XCTAssertEqual(AttachmentCrypto.cleanName(".hidden"), "file.hidden")
        XCTAssertEqual(AttachmentCrypto.cleanName("  "), "File")
        let s = try store()
        let id = s.items[0].id
        for i in 0..<AttachmentLimits.perItem { try s.addFile(bytes(10, seed: UInt8(i)), name: "f\(i)", type: "public.data", to: id) }
        XCTAssertThrowsError(try s.addFile(bytes(10), name: "one more", type: "public.data", to: id)) { XCTAssertEqual($0 as? AttachmentError, .itemFull) }
    }

    func testAddRemoveAndExpiry() throws {
        let s = try store()
        let id = s.items[0].id
        let a = try s.addFile(bytes(1200), name: "front.jpg", type: "public.jpeg", to: id)
        XCTAssertEqual(s.items[0].files.map(\.name), ["front.jpg"])
        XCTAssertTrue(a.chunks.allSatisfy(ChunkCache.has))
        XCTAssertEqual(ChunkCache.pending, Set(a.chunks), "waits for the next sync to upload")
        s.removeFile(a.id, from: id)
        XCTAssertTrue(s.items[0].files.isEmpty, "removed files are hidden at once")
        XCTAssertEqual(s.payload.referencedChunks, Set(a.chunks), "but kept for the Trash period so other devices catch up")
        var p = s.payload
        Sync.expireTrash(&p, now: Date().addingTimeInterval(VaultItem.trashDays * 86_400 + 60))
        XCTAssertTrue(p.referencedChunks.isEmpty, "gone after 30 days")
        XCTAssertNil(p.items[0].attachments)
    }

    func testOlderPayloadWithoutFilesStillOpensAndNewOneRoundTrips() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"Old"}"#
        let it = try JSONDecoder.vault.decode(VaultItem.self, from: Data(old.utf8))
        XCTAssertNil(it.attachments)
        let s = try store()
        try s.addFile(bytes(300), name: "a.txt", type: "public.plain-text", to: s.items[0].id)
        let back = try JSONDecoder.vault.decode(VaultItem.self, from: JSONEncoder.vault.encode(s.items[0]))
        let a = try XCTUnwrap(back.attachments?.first), b = try XCTUnwrap(s.items[0].attachments?.first)
        XCTAssertEqual([a.id.uuidString, a.name, a.type] + a.chunks, [b.id.uuidString, b.name, b.type] + b.chunks)
        XCTAssertEqual([a.key, a.digest], [b.key, b.digest])
        XCTAssertEqual(a.size, b.size)
    }

    func testBackupCarriesSealedFilesAndRestoreOpensThem() async throws {
        let s = try store()
        let plain = bytes(1_700_000, seed: 3)
        let a = try s.addFile(plain, name: "deed.pdf", type: "com.adobe.pdf", to: s.items[0].id)
        let data = try s.makeBackup()
        XCTAssertNil(data.range(of: plain.subdata(in: 5000..<5064)), "the backup holds files sealed")
        s.eraseEverything()
        XCTAssertFalse(ChunkCache.has(a.chunks[0]), "erase removes the sealed files from this device")
        let r = VaultStore()
        try await r.restoreBackup(data, secret: master)
        let restored = try XCTUnwrap(r.items.first?.files.first)
        let opened = try await Sync.fileData(restored, store: r)
        XCTAssertEqual(opened, plain)
        XCTAssertEqual(ChunkCache.pending, Set(a.chunks), "restored files upload with the next sync")
    }

    /// Against the local worker: files upload before the vault, a second device downloads and opens
    /// them, and chunks nothing refers to are deleted from the server.
    func testSyncUploadsDownloadsAndCleansUp() async throws {
        let s = try store()
        let sync = Sync(store: s)
        UserDefaults.standard.set(true, forKey: Sync.enabledKey); sync.enabled = true
        await sync.syncNow()
        try XCTSkipUnless(sync.status == "Up to date", "start the local worker (npx wrangler dev --local --port 8787)")
        let k = try XCTUnwrap(s.syncKey)
        let id = Sync.vaultID(k), tok = Sync.token(k)

        let plain = bytes(1_300_000, seed: 9)
        let a = try s.addFile(plain, name: "card.png", type: "public.png", to: s.items[0].id)
        await sync.syncNow()
        XCTAssertEqual(sync.status, "Up to date")
        XCTAssertTrue(ChunkCache.pending.isEmpty)
        let onServer = Set(try await Sync.listChunks(id: id, token: tok).map(\.id))
        XCTAssertEqual(onServer, Set(a.chunks))
        // The server copy is sealed.
        let raw = try await Sync.getChunk(id: id, token: tok, chunk: a.chunks[0])
        XCTAssertNil(raw?.range(of: plain.subdata(in: 100..<164)))
        // Without the vault's token nothing is readable.
        let wrong = try? await Sync.getChunk(id: id, token: String(repeating: "0", count: 43), chunk: a.chunks[0])
        XCTAssertNil(wrong ?? nil)
    }

    func testSecondDeviceOpensFileFromServer() async throws {
        let s = try store()
        let sync = Sync(store: s)
        UserDefaults.standard.set(true, forKey: Sync.enabledKey); sync.enabled = true
        await sync.syncNow()
        try XCTSkipUnless(sync.status == "Up to date", "start the local worker")
        let plain = bytes(900_000, seed: 4)
        let a = try s.addFile(plain, name: "id.jpg", type: "public.jpeg", to: s.items[0].id)
        await sync.syncNow()
        // Same vault, files gone from this device (as on a newly joined one): it downloads them.
        for c in a.chunks { ChunkCache.remove(c) }
        let opened = try await Sync.fileData(a, store: s)
        XCTAssertEqual(opened, plain)
        XCTAssertTrue(a.chunks.allSatisfy(ChunkCache.has), "kept sealed for next time")
    }

    func testOrphanChunksAreDeletedAfterGrace() async throws {
        let s = try store()
        let sync = Sync(store: s)
        UserDefaults.standard.set(true, forKey: Sync.enabledKey); sync.enabled = true
        await sync.syncNow()
        try XCTSkipUnless(sync.status == "Up to date", "start the local worker")
        let k = try XCTUnwrap(s.syncKey)
        let id = Sync.vaultID(k), tok = Sync.token(k)
        let a = try s.addFile(bytes(2000), name: "x", type: "public.data", to: s.items[0].id)
        await sync.syncNow()
        // Item deleted for good: nothing refers to the chunks any more.
        s.deleteNow(s.items[0].id)
        await sync.syncNow()
        await sync.reconcileFiles(id: id, token: tok, force: true)
        let still = try await Sync.listChunks(id: id, token: tok)
        XCTAssertEqual(Set(still.map(\.id)), Set(a.chunks),
                       "a fresh orphan stays for a day, in case another device is mid-upload")
        XCTAssertFalse(ChunkCache.has(a.chunks[0]), "but leaves this device at once")
        // Once older than the grace period, it is deleted from the server too.
        let grace = Sync.orphanGrace
        Sync.orphanGrace = -60
        defer { Sync.orphanGrace = grace }
        await sync.reconcileFiles(id: id, token: tok, force: true)
        let after = try await Sync.listChunks(id: id, token: tok)
        XCTAssertTrue(after.isEmpty)
    }
}
