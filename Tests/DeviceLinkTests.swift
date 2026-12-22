import XCTest
import CryptoKit
import CoreImage
@testable import Vault

/// Linking a Mac by QR code (DeviceLink): the Swift sender and requester against the local worker.
@MainActor
final class DeviceLinkTests: XCTestCase {
    let phoneMaster = "test-only-phone-master-1"
    let macMaster = "test-only-mac-master-22"

    override func setUp() async throws { Lockout.reset(); VaultStore().eraseEverything() }
    override func tearDown() async throws {
        UserDefaults.standard.set(false, forKey: Sync.enabledKey)
        Lockout.reset(); VaultStore().eraseEverything()
    }

    /// A synced throwaway vault, as on the iPhone. Returns the store and its recovery code.
    private func syncedPhone() async throws -> (VaultStore, String) {
        let store = VaultStore()
        let recovery = try store.create(master: phoneMaster, useBiometrics: false)
        store.finishSetup()
        store.add([VaultItem(title: "Example", username: "a@example.com", password: "harbor-Tangle-7", urls: ["example.test"]),
                   VaultItem(title: "Other", username: "b@example.com", password: "orbit-Lamp-4", urls: ["other.test"])])
        let sync = Sync(store: store)
        UserDefaults.standard.set(true, forKey: Sync.enabledKey); sync.enabled = true
        await sync.syncNow()
        try XCTSkipUnless(sync.status == "Up to date", "start the local worker (npx wrangler dev --local --port 8787)")
        return (store, recovery)
    }

    /// Polls the Mac side until it reaches a step other than waiting (or 20 s pass).
    private func drive(_ mac: DeviceLink.Requester) async throws -> DeviceLink.Requester.Step {
        for _ in 0..<100 {
            let step = try await mac.poll()
            if case .waiting = step { try await Task.sleep(nanoseconds: 200_000_000); continue }
            return step
        }
        throw DeviceLink.LinkError.noAnswer
    }

    /// Runs the iPhone's handshake and the Mac's polling side by side. Returns both match numbers.
    private func handshake(_ sender: DeviceLink.Sender, _ mac: DeviceLink.Requester) async throws -> (phone: String, mac: String) {
        let phone = Task { try await sender.handshake(deviceName: "Test iPhone", timeout: 20, pollEvery: 200_000_000) }
        guard case .compare(let n, let from) = try await drive(mac) else { XCTFail("no number on the Mac"); throw DeviceLink.LinkError.bad }
        XCTAssertEqual(from, "Test iPhone")
        return (try await phone.value, n)
    }

    func testQRRoundTripAndTampering() throws {
        let r = DeviceLink.Requester(name: "Studio Mac")
        let parsed = try XCTUnwrap(DeviceLink.parse(r.qr))
        XCTAssertEqual(parsed, r.request)
        XCTAssertEqual(parsed.name, "Studio Mac")
        XCTAssertNil(ChromeLink.parse(r.qr), "a Mac QR is never read as a Chrome QR")
        XCTAssertNil(DeviceLink.parse("vault-link:" + r.qr.dropFirst(DeviceLink.prefix.count)))
        XCTAssertNil(DeviceLink.parse(DeviceLink.oldPrefix + r.qr.dropFirst(DeviceLink.prefix.count)), "the old typed-code version is not used")
        XCTAssertNil(DeviceLink.parse(r.qr + "x"))
        XCTAssertEqual(DeviceLink.cleanName("A\nB" + String(repeating: "x", count: 60)).count, 40)
    }

    /// The exact checks the iPhone's Link a Mac or Browser scanner uses, on a Mac-made code.
    func testIPhoneScannerTakesTheMacCode() throws {
        let r = DeviceLink.Requester(name: "Sam\u{2019}s MacBook Pro")
        let s = r.qr
        XCTAssertTrue(ChromeLink.parse(s) != nil || DeviceLink.parse(s) != nil, "the link scanner accepts it")
        XCTAssertNil(JoinLink.code(from: s), "the sync-code scanner does not mistake it for a sync code")
        XCTAssertLessThanOrEqual(s.utf8.count, 122, "fits a version 7 QR code at level M")
        XCTAssertEqual(DeviceLink.parse(s)?.macKey, r.request.macKey, "the compressed key comes back whole")
        let long = "\(DeviceLink.prefix)\(r.channel).\(r.request.macKey.base64URL).\(Data(r.request.name.utf8).base64URL)"
        XCTAssertEqual(DeviceLink.parse(long), r.request)
    }

    /// Draw the QR the Mac shows, shrink it to about what a phone camera sees at arm's length
    /// (2 pixels per module), and read it back.
    func testMacQRCodeReadsAtLowResolution() throws {
        let r = DeviceLink.Requester(name: "Sam\u{2019}s MacBook Pro")
        let full = try XCTUnwrap(QRCodeImage.make(r.qr))
        let modules = full.width / 10
        XCTAssertLessThanOrEqual(modules, 45 + 8, "version 7 or smaller")
        let small = CIImage(cgImage: full).transformed(by: CGAffineTransform(scaleX: 0.2, y: 0.2))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let text = detector.features(in: small).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
        XCTAssertEqual(text, r.qr)
    }

    /// The happy path, with nothing typed: scan, same number on both, They Match on both, Face ID.
    /// The Mac ends up with the same vault, the same master password and the same recovery code.
    func testScanOnlyLinkGivesTheMacTheSameVaultAndPassword() async throws {
        let (phone, recovery) = try await syncedPhone()
        let titles = phone.items.map(\.title).sorted()
        let mac = DeviceLink.Requester(name: "Test Mac")
        guard case .waiting = try await mac.poll() else { return XCTFail("nothing before the iPhone scans") }
        let sender = try DeviceLink.Sender(request: try XCTUnwrap(DeviceLink.parse(mac.qr)))
        let numbers = try await handshake(sender, mac)
        XCTAssertEqual(numbers.phone, numbers.mac, "both screens show the same number")
        XCTAssertEqual(numbers.phone.count, 7)

        try await sender.send(store: phone, deviceName: "Test iPhone")
        // Sent, but the Mac does not touch it until They Match is clicked there.
        for _ in 0..<3 {
            guard case .compare = try await mac.poll() else { return XCTFail("the Mac took the vault before They Match") }
        }
        mac.match()
        guard case .ready(let accepted) = try await drive(mac) else { return XCTFail("no vault after They Match") }
        XCTAssertEqual(accepted.from, "Test iPhone")
        XCTAssertNil(accepted.envelope.bioWrap, "the iPhone's Face ID wrap never travels")

        // The Mac is a separate device with no vault yet.
        phone.eraseEverything()
        let store = VaultStore()
        try await Sync.join(linked: accepted, store: store, useBiometrics: false)
        XCTAssertEqual(store.state, .unlocked)
        XCTAssertEqual(store.items.map(\.title).sorted(), titles)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: Sync.enabledKey))
        XCTAssertGreaterThan(UserDefaults.standard.integer(forKey: Sync.versionKey), 0)

        let reopened = VaultStore()
        XCTAssertNoThrow(try reopened.unlock(master: phoneMaster), "the Mac unlocks with the iPhone's master password")
        let viaRecovery = try VaultCrypto.unwrap(RecoveryEnvelope(reopened.portableEnvelope()), recoveryCode: recovery)
        XCTAssertEqual(Sync.vaultID(viaRecovery), accepted.id, "the saved recovery code still opens it")

        let sync = Sync(store: reopened); sync.enabled = true
        await sync.syncNow()
        XCTAssertEqual(sync.status, "Up to date")
    }

    /// The link package against the server's 4096-byte limit.
    func testLinkPackageFitsTheServerLimit() async throws {
        let (phone, _) = try await syncedPhone()
        let size = try DeviceLink.Sender.packageBodySize(store: phone)
        print("LINK_PACKAGE_BYTES \(size)")
        XCTAssertLessThan(size, 4096)
    }

    /// Cancel on the Mac: the vault the iPhone already sent is never read, and the Mac stores nothing.
    func testCancelOnTheMacTakesNothing() async throws {
        let (phone, _) = try await syncedPhone()
        let mac = DeviceLink.Requester(name: "Test Mac")
        let sender = try DeviceLink.Sender(request: try XCTUnwrap(DeviceLink.parse(mac.qr)))
        _ = try await handshake(sender, mac)
        try await sender.send(store: phone, deviceName: "Test iPhone")
        mac.cancel()
        do { _ = try await mac.poll(); XCTFail() } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .expired) }
        mac.match()
        do { _ = try await mac.poll(); XCTFail("nothing after cancel") } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .expired) }
    }

    /// Someone who saw the QR code races the iPhone and says hello first. The iPhone gets no answer and
    /// shows no number; the Mac shows the racer's number, which the iPhone never shows, so the user has
    /// nothing to match and the iPhone sends nothing.
    func testRacedChannelGivesNoMatchingNumber() async throws {
        _ = try await syncedPhone()
        let mac = DeviceLink.Requester(name: "Test Mac")
        let request = try XCTUnwrap(DeviceLink.parse(mac.qr))
        let racer = try DeviceLink.Sender(request: request)
        let racerNumbers = try await handshake(racer, mac)
        let phone = try DeviceLink.Sender(request: request)
        // The server takes the second hello once the first was read, but the Mac never answers it.
        do { _ = try await phone.handshake(deviceName: "Test iPhone", timeout: 3, pollEvery: 200_000_000); XCTFail("second hello answered") }
        catch { XCTAssertEqual(error as? DeviceLink.LinkError, .noAnswer) }
        XCTAssertNil(phone.number)
        XCTAssertEqual(racerNumbers.mac, racerNumbers.phone)
        mac.cancel()
    }

    /// A QR code swapped by someone in the middle, who relays to the real Mac as a fake iPhone: the
    /// iPhone and the Mac are in two different sessions and show different numbers.
    func testSwappedQRCodeGivesDifferentNumbers() async throws {
        _ = try await syncedPhone()
        let realMac = DeviceLink.Requester(name: "Test Mac")
        let fakeMac = DeviceLink.Requester(name: "Test Mac")     // what the swapped QR leads to
        let fakePhone = try DeviceLink.Sender(request: try XCTUnwrap(DeviceLink.parse(realMac.qr)))
        let phone = try DeviceLink.Sender(request: try XCTUnwrap(DeviceLink.parse(fakeMac.qr)))
        let phoneSide = try await handshake(phone, fakeMac)
        let macSide = try await handshake(fakePhone, realMac)
        XCTAssertNotEqual(phoneSide.phone, macSide.mac, "the user sees two different numbers")
        realMac.cancel(); fakeMac.cancel()
    }

    /// Anyone else who posts a vault on the channel is refused, and only the key the Mac showed the
    /// number for is accepted.
    func testVaultFromAnotherKeyIsRefused() async throws {
        let (phone, _) = try await syncedPhone()
        let mac = DeviceLink.Requester(name: "Test Mac")
        let request = try XCTUnwrap(DeviceLink.parse(mac.qr))
        let sender = try DeviceLink.Sender(request: request)
        _ = try await handshake(sender, mac)
        // A second device with its own key drops a package on the vault channel first.
        let other = P256.KeyAgreement.PrivateKey()
        let k = DeviceLink.boxKey(try other.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: request.macKey)), channel: request.channel)
        try await DeviceLink.put(DeviceLink.sub("vault", request.channel), pub: other.publicKey.x963Representation,
                                 box: DeviceLink.seal(DeviceLink.Nonce(v: 2, nonce: Data(count: 32)), key: k, aad: "lm2-vault"))
        mac.match()
        do { _ = try await drive(mac); XCTFail() } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .bad) }
        // The attempt is over on the Mac: even the real iPhone's package is not taken any more.
        try? await sender.send(store: phone, deviceName: "x")
        do { _ = try await mac.poll(); XCTFail() } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .expired) }
    }

    func testMatchNumberCoversEveryInput() {
        let base: [Data] = [Data(repeating: 1, count: 65), Data(repeating: 2, count: 65), Data(repeating: 3, count: 32), Data(repeating: 4, count: 32)]
        let n = DeviceLink.matchNumber(channel: "c", macKey: base[0], phoneKey: base[1], macNonce: base[2], phoneNonce: base[3])
        XCTAssertEqual(n, "866 687", "the same vector the Chrome test checks")
        XCTAssertTrue(n.replacingOccurrences(of: " ", with: "").allSatisfy(\.isNumber))
        for i in 0..<4 {
            var d = base; d[i][0] ^= 1
            XCTAssertNotEqual(DeviceLink.matchNumber(channel: "c", macKey: d[0], phoneKey: d[1], macNonce: d[2], phoneNonce: d[3]), n)
        }
        XCTAssertNotEqual(DeviceLink.matchNumber(channel: "d", macKey: base[0], phoneKey: base[1], macNonce: base[2], phoneNonce: base[3]), n)
        XCTAssertNotEqual(DeviceLink.commitment(base[2]), DeviceLink.commitment(base[3]))
    }

    /// An eavesdropper who grabs the hello cannot open it, and the Mac then never shows a number.
    func testOthersCannotOpenTheHello() async throws {
        _ = try await syncedPhone()
        let mac = DeviceLink.Requester(name: "Test Mac")
        let request = try XCTUnwrap(DeviceLink.parse(mac.qr))
        let sender = try DeviceLink.Sender(request: request)
        let phone = Task { try await sender.handshake(deviceName: "x", timeout: 2, pollEvery: 200_000_000) }
        var grabbed: (pub: Data, box: Data)?
        for _ in 0..<20 where grabbed == nil { grabbed = try await DeviceLink.get(request.channel); if grabbed == nil { try await Task.sleep(nanoseconds: 50_000_000) } }
        let g = try XCTUnwrap(grabbed)
        let thief = P256.KeyAgreement.PrivateKey()
        let shared = try thief.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: g.pub))
        XCTAssertThrowsError(try DeviceLink.open(DeviceLink.Hello.self, g.box, key: DeviceLink.boxKey(shared, channel: request.channel), aad: "lm2-hello"))
        do { _ = try await phone.value; XCTFail() } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .noAnswer) }
        guard case .waiting = try await mac.poll() else { return XCTFail() }
        mac.cancel()
    }

    /// A recovery-code join first shows what it found (count, last change, device) and saves nothing;
    /// only the confirmed step saves, and exactly that copy.
    func testRecoveryJoinPreviewsBeforeSaving() async throws {
        let (phone, recovery) = try await syncedPhone()
        let id = Sync.vaultID(try XCTUnwrap(phone.syncKey))
        phone.eraseEverything()
        let before = Date()
        let p = try await Sync.prepareJoin(code: id, recoveryCode: recovery)
        XCTAssertEqual(VaultKeychain.vaultPresence(), .missing, "nothing saved before the person confirms")
        XCTAssertEqual(p.itemCount, 2)
        let last = try XCTUnwrap(p.lastChange)
        XCTAssertLessThan(abs(last.timeIntervalSince(before)), 120, "the newest change is the one just made")
        let mac = VaultStore()
        try await Sync.finishJoin(p, recoveryCode: recovery, master: "another-Test-Master-9", store: mac, useBiometrics: false)
        XCTAssertEqual(mac.state, .unlocked)
        XCTAssertEqual(mac.items.count, 2)
    }

    /// The last-change stamp is the newest date anywhere in the sealed copy, and names the device seen last.
    func testLastChangeIsTheNewestDateInsideTheCopy() {
        var p = VaultPayload()
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(p.lastChange?.at)
        p.items = [VaultItem(title: "A", modified: old)]
        p.devices = [SyncedDevice(id: "1", name: "Old iPad", platform: "iPhone", lastSeen: old.addingTimeInterval(-60)),
                     SyncedDevice(id: "2", name: "Sam's iPhone", platform: "iPhone", lastSeen: old.addingTimeInterval(60))]
        XCTAssertEqual(p.lastChange?.at, old.addingTimeInterval(60))
        XCTAssertEqual(p.lastChange?.device, "Sam's iPhone")
        p.deleted = ["x": old.addingTimeInterval(600)]
        XCTAssertEqual(p.lastChange?.at, old.addingTimeInterval(600), "a deletion counts as a change")
        p.masterChanged = old.addingTimeInterval(900)
        XCTAssertEqual(p.lastChange?.at, old.addingTimeInterval(900))
    }

    /// Chrome's scan-only code goes through the same handshake and says which kind of device it is.
    func testChromeScanCodeParses() throws {
        let key = P256.KeyAgreement.PrivateKey().publicKey
        let s = "vault-chrome2:\(String(repeating: "ab", count: 16)).\(key.compressedRepresentation.base64URL).\(Data("Chrome on this Mac".utf8).base64URL)"
        let r = try XCTUnwrap(DeviceLink.parse(s))
        XCTAssertEqual(r.kind, .chrome)
        XCTAssertEqual(r.macKey, key.x963Representation)
        XCTAssertEqual(r.name, "Chrome on this Mac")
        XCTAssertNil(ChromeLink.parse(s))
        XCTAssertEqual(DeviceLink.parse(DeviceLink.Requester(name: "Mac").qr)?.kind, .mac)
    }

    /// The iPhone's newest-version marker travels with the link: a server that hands the new Mac an
    /// older copy than the iPhone already saw is refused, even though the Mac never synced before.
    func testNewMacRefusesAnOlderCopyThanTheIPhoneSaw() async throws {
        let (phone, _) = try await syncedPhone()
        let k = try XCTUnwrap(phone.syncKey)
        let id = Sync.vaultID(k)
        let cp = try XCTUnwrap(try Sync.checkpoint(for: id), "the iPhone pinned what it synced")
        let ahead = SyncCheckpoint(id: id, version: cp.version + 1, digest: cp.digest)
        let env = try phone.portableEnvelope()
        phone.eraseEverything()
        let mac = VaultStore()
        let a = DeviceLink.Accepted(id: id, key: k, envelope: env, from: "x", checkpoint: ahead)
        do { try await Sync.join(linked: a, store: mac, useBiometrics: false); XCTFail("older copy accepted") }
        catch { guard case Sync.SyncError.rollback = error else { return XCTFail("\(error)") } }
        XCTAssertEqual(VaultKeychain.vaultPresence(), .missing, "nothing saved")
        let ok = DeviceLink.Accepted(id: id, key: k, envelope: env, from: "x", checkpoint: cp)
        try await Sync.join(linked: ok, store: mac, useBiometrics: false)
        XCTAssertEqual(mac.state, .unlocked)
    }

    func testExpiredRequestIsRefused() async throws {
        let mac = DeviceLink.Requester(name: "Test Mac", now: Date().addingTimeInterval(-DeviceLink.lifetime - 5))
        do { _ = try await mac.poll(); XCTFail() } catch { XCTAssertEqual(error as? DeviceLink.LinkError, .expired) }
    }

    /// A QR code already used once cannot start a second link.
    func testUsedQRCodeIsRefused() async throws {
        _ = try await syncedPhone()
        let mac = DeviceLink.Requester(name: "Test Mac")
        let request = try XCTUnwrap(DeviceLink.parse(mac.qr))
        _ = try await handshake(try DeviceLink.Sender(request: request), mac)
        let again = try DeviceLink.Sender(request: request)
        do { _ = try await again.handshake(deviceName: "x", timeout: 2); XCTFail() }
        catch { XCTAssertEqual(error as? DeviceLink.LinkError, .noAnswer) }
        XCTAssertNil(again.number, "no number to match")
        mac.cancel()
    }

    /// The link waits for a sync that was already running (as on the iPhone, where turning Sync on, the
    /// 30-second pull or a pending push may be mid-flight) instead of reading a stale "not synced" state
    /// and failing with nothing sent.
    func testSyncAndWaitFinishesASyncAlreadyRunning() async throws {
        let (phone, _) = try await syncedPhone()
        let sync = Sync(store: phone)          // a fresh Sync starts as "syncing", like after launch
        XCTAssertEqual(sync.state, .syncing)
        let running = Task { await sync.syncNow() }
        await Task.yield()
        await sync.syncNow()                   // the old call: returns at once while the other sync runs
        let staleState = sync.state
        await sync.syncAndWait()
        XCTAssertEqual(sync.state, .synced)
        _ = await running.value
        XCTAssertEqual(staleState, .syncing, "the old call saw a sync still running and the link gave up")
    }

    func testLinkedJoinNeverReplacesALockedVault() async throws {
        let store = VaultStore()
        _ = try store.create(master: phoneMaster, useBiometrics: false)
        store.finishSetup()
        let k = try XCTUnwrap(store.syncKey)
        let locked = VaultStore()
        XCTAssertNotEqual(locked.state, .unlocked)
        let a = DeviceLink.Accepted(id: Sync.vaultID(k), key: k, envelope: try store.portableEnvelope(), from: "x")
        do { try await Sync.join(linked: a, store: locked, useBiometrics: false); XCTFail() }
        catch { guard case VaultError.vaultExists = error else { return XCTFail("\(error)") } }
    }
}
