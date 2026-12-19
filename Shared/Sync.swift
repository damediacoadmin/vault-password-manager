import Foundation
import CryptoKit

struct SyncCheckpoint: Codable {
    var id: String
    var version: Int
    var digest: Data
}

/// End-to-end encrypted sync through Cloudflare. The server stores only the sealed vault and the
/// recovery-code wrap. The vault ID and the server password are derived from the vault key, so
/// only a device that has unlocked the vault can read or write it.
@MainActor
final class Sync: ObservableObject {
    /// Sync server, set at build time with VAULT_SYNC_URL (see local.yml). Ends with "/v/".
    static let base: URL = server
    /// Debug tests can sync only to a local worker named by VAULT_TEST_SYNC_URL.
    static let server: URL = {
        if TestMode.isOn {
            let value = ProcessInfo.processInfo.environment["VAULT_TEST_SYNC_URL"] ?? ""
            if let url = URL(string: value), url.scheme == "http",
               ["127.0.0.1", "localhost", "::1"].contains(url.host ?? ""), value.hasSuffix("/v/") { return url }
            return URL(string: "https://sync.invalid/v/")!
        }
        let s = (Bundle.main.object(forInfoDictionaryKey: "VaultSyncURL") as? String) ?? ""
        return URL(string: s.isEmpty || s.hasPrefix("$(") ? "https://sync.invalid/v/" : s)!
    }()
    static var configured: Bool { base.host != "sync.invalid" }

    static let enabledKey = TestMode.isOn ? "testSyncEnabled" + TestMode.slot : "syncEnabled"
    static let versionKey = TestMode.isOn ? "testSyncVersion" + TestMode.slot : "syncVersion"
    static let deviceIDKey = TestMode.isOn ? "testSyncDeviceID" + TestMode.slot : "syncDeviceID"

    @Published var enabled = UserDefaults.standard.bool(forKey: Sync.enabledKey)
    @Published var status = "Off"
    @Published var lastSynced: Date?
    @Published var state: LinkState = .off
    enum LinkState { case off, syncing, synced, offline }
    private var pollTimer: Timer?

    static var deviceID: String {
        if let s = UserDefaults.standard.string(forKey: deviceIDKey) { return s }
        let s = UUID().uuidString; UserDefaults.standard.set(s, forKey: deviceIDKey); return s
    }
    static var thisDevice: SyncedDevice {
        #if os(iOS)
        return SyncedDevice(id: deviceID, name: "iPhone", platform: "iPhone", lastSeen: Date())
        #else
        return SyncedDevice(id: deviceID, name: Host.current().localizedName ?? "Mac", platform: "Mac", lastSeen: Date())
        #endif
    }

    /// Other devices on this vault, seen in the last 30 days.
    var otherDevices: [SyncedDevice] {
        (store.payload.devices ?? []).filter { $0.id != Self.deviceID && $0.lastSeen > Date().addingTimeInterval(-30 * 86_400) }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Short line for headers: "SYNCED 4:12 PM · 2 DEVICES".
    var summary: String {
        switch state {
        case .off: return "Sync off"
        case .syncing: return "Syncing"
        case .offline: return "Offline"
        case .synced:
            let n = otherDevices.count + 1
            return "Synced \((lastSynced ?? Date()).formatted(date: .omitted, time: .shortened)) · \(n) device\(n == 1 ? "" : "s")"
        }
    }

    /// Pulls every 30 seconds while the vault is open, so changes from the other device show up.
    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.enabled, self.store.state == .unlocked else { return }
                await self.syncNow()
            }
        }
    }

    let store: VaultStore
    private var version = UserDefaults.standard.integer(forKey: Sync.versionKey)
    private var pushTask: Task<Void, Never>?
    private var busy = false

    enum SyncError: LocalizedError {
        case rollback, retired, wouldEmpty, tooLarge
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "Your vault is too large to sync (the limit is about 4 MB). Remove large notes or attachments, then try again."
            case .wouldEmpty: return "Sync paused: this device would remove most of your synced items. Nothing was sent."
            case .rollback: return "Rollback detected. The sync server returned an older or mismatched vault."
            case .retired: return "This vault copy was retired. Rejoin from an active device."
            }
        }
    }

    enum RotationError: LocalizedError {
        case busy, serverUnavailable, changed, uploadFailed
        var errorDescription: String? {
            switch self {
            case .busy: return "Wait for the current sync to finish, then try again."
            case .serverUnavailable: return "The sync server is needed to retire the old vault copy. Try again when it is available."
            case .changed: return "The vault changed during rotation. Try again."
            case .uploadFailed: return "The new vault could not be saved to the sync server. Your old vault is still active."
            }
        }
    }

    struct RotationResult {
        var recoveryCode: String
    }

    init(store: VaultStore) {
        self.store = store
        store.onPersist = { [weak self] in self?.schedulePush() }
        if enabled { status = "On"; state = .syncing }
        startPolling()
    }

    // MARK: Identity

    static func vaultID(_ k: SymmetricKey) -> String {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: k, info: Data("vault-sync-id-v1".utf8), outputByteCount: 16)
            .withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }
    static func token(_ k: SymmetricKey) -> String {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: k, info: Data("vault-sync-auth-v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }

    static func checkpoint(for id: String) throws -> SyncCheckpoint? {
        guard let data = try VaultKeychain.readCheckpoint() else { return nil }
        let saved = try JSONDecoder().decode(SyncCheckpoint.self, from: data)
        return saved.id == id ? saved : nil
    }

    private static func checkedRemote(version: Int, sealed: Data, id: String, key: SymmetricKey) throws -> VaultPayload {
        let pinned = try checkpoint(for: id)
        if let pinned, version < pinned.version ||
            (version == pinned.version && Data(SHA256.hash(data: sealed)) != pinned.digest) { throw SyncError.rollback }
        let payload = try VaultCrypto.openPayload(sealed, key: key)
        // A pinned legacy ciphertext can be read again unchanged until the first upgraded write.
        if let revision = payload.syncRevision { guard revision == version else { throw SyncError.rollback } }
        else if let pinned, version != pinned.version { throw SyncError.rollback }
        return payload
    }

    private static func checkpointData(id: String, version: Int, sealed: Data) throws -> Data {
        let value = SyncCheckpoint(id: id, version: version, digest: Data(SHA256.hash(data: sealed)))
        return try JSONEncoder().encode(value)
    }

    private static func pin(id: String, version: Int, sealed: Data) throws {
        try VaultKeychain.writeCheckpoint(checkpointData(id: id, version: version, sealed: sealed))
    }

    private func stillOnVault(_ id: String) -> Bool {
        store.state == .unlocked && store.syncKey.map { Self.vaultID($0) == id } == true
    }

    private static func snapshot(_ payload: VaultPayload) throws -> Data {
        let encoder = JSONEncoder.vault
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(payload)
    }

    /// Short code shown on the first device and typed on the next one: the vault ID in groups of 4.
    var syncCode: String? {
        guard let k = store.syncKey else { return nil }
        let id = Self.vaultID(k).uppercased()
        return stride(from: 0, to: id.count, by: 4).map { i in
            String(id[id.index(id.startIndex, offsetBy: i)..<id.index(id.startIndex, offsetBy: min(i + 4, id.count))])
        }.joined(separator: "-")
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        status = on ? "On" : "Off"
        state = on ? .syncing : .off
        if on { Task { await syncNow() } }
    }

    /// Change both the vault key and recovery code. Retire the old server ID only if no other
    /// device has written since our read, then atomically switch the local Keychain vault pair.
    func rotate(master: String) async throws -> RotationResult {
        guard !busy else { throw RotationError.busy }
        try store.verifyMaster(master)
        guard let oldKey = store.syncKey else { throw VaultError.noVault }
        let oldID = Self.vaultID(oldKey), oldToken = Self.token(oldKey)
        let hadSynced = UserDefaults.standard.integer(forKey: Self.versionKey) > 0
        if enabled && !Self.configured { throw RotationError.serverUnavailable }
        busy = true
        pushTask?.cancel()
        defer { busy = false }

        var oldExists = false
        var oldRetired = false
        var oldVersion = 0
        if Self.configured {
            var fetched: (version: Int, payload: Data)?
            do { fetched = try await Self.getRemote(id: oldID, token: oldToken) }
            catch SyncError.retired { oldRetired = true }
            guard stillOnVault(oldID) else { throw RotationError.changed }
            if let remote = fetched {
                let p = try Self.checkedRemote(version: remote.version, sealed: remote.payload, id: oldID, key: oldKey)
                try Self.pin(id: oldID, version: remote.version, sealed: remote.payload)
                store.applyRemote(p)
                oldExists = true
                oldVersion = remote.version
            } else if !oldRetired {
                if hadSynced { throw SyncError.rollback }
                if try Self.checkpoint(for: oldID) != nil { throw SyncError.rollback }
            }
        } else {
            if hadSynced { throw RotationError.serverUnavailable }
            if try Self.checkpoint(for: oldID) != nil { throw RotationError.serverUnavailable }
        }

        let newKey = SymmetricKey(size: .bits256)
        let code = VaultCrypto.newRecoveryCode()
        var envelope = try VaultCrypto.makeEnvelope(vaultKey: newKey, master: master, recoveryCode: code)
        if store.hasBiometrics && VaultCrypto.biometryAvailable {
            try VaultCrypto.addBiometrics(&envelope, vaultKey: newKey)
        }
        let shouldUpload = Self.configured && (enabled || oldExists || oldRetired)
        var nextPayload = store.payload
        nextPayload.devices = [Self.thisDevice]
        nextPayload.syncRevision = shouldUpload ? 1 : nil
        let snapshot = try Self.snapshot(store.payload)
        let newID = Self.vaultID(newKey), newToken = Self.token(newKey)
        var sealed = Data()
        if shouldUpload {
            sealed = try VaultCrypto.sealPayload(nextPayload, key: newKey)
            let portable = try JSONEncoder.vault.encode(RecoveryEnvelope(envelope))
            let result = try await put(id: newID, token: newToken, version: 0, payload: sealed, envelope: portable)
            guard result.newVersion == 1 else { throw RotationError.uploadFailed }
        }

        guard store.state == .unlocked, let stillKey = store.syncKey,
              Self.vaultID(stillKey) == oldID,
              try Self.snapshot(store.payload) == snapshot else {
            if shouldUpload { try? await Self.retire(id: newID, token: newToken, version: 1) }
            throw RotationError.changed
        }

        let checkpoint = shouldUpload ? try Self.checkpointData(id: newID, version: 1, sealed: sealed) : nil
        if oldExists {
            do { try await Self.retire(id: oldID, token: oldToken, version: oldVersion) }
            catch {
                if shouldUpload { try? await Self.retire(id: newID, token: newToken, version: 1) }
                throw error
            }
        }
        #if DEBUG
        if TestMode.isOn && ProcessInfo.processInfo.environment["VAULT_TEST_CRASH_AFTER_RETIRE"] == "1" {
            fflush(stdout); exit(89)
        }
        #endif
        guard stillOnVault(oldID), try Self.snapshot(store.payload) == snapshot else {
            if shouldUpload { try? await Self.retire(id: newID, token: newToken, version: 1) }
            throw RotationError.changed
        }
        do {
            try store.installRotation(key: newKey, envelope: envelope, payload: nextPayload,
                                      checkpoint: checkpoint)
        } catch {
            if shouldUpload { try? await Self.retire(id: newID, token: newToken, version: 1) }
            throw error
        }
        UserDefaults.standard.set(shouldUpload ? 1 : 0, forKey: Self.versionKey)
        version = shouldUpload ? 1 : 0
        status = enabled && shouldUpload ? "Up to date" : "Off"
        state = enabled && shouldUpload ? .synced : .off
        if enabled && shouldUpload { lastSynced = Date() }
        return RotationResult(recoveryCode: code)
    }

    /// Deletes the encrypted copy on the sync server and turns sync off on this device. The server
    /// keeps only a "retired" marker so an old device cannot recreate it, so other devices stop
    /// syncing. Items stay on this device. Syncing again later needs a rotated vault key.
    func deleteServerCopy() async throws {
        guard !busy else { throw RotationError.busy }
        guard let k = store.syncKey else { throw VaultError.noVault }
        guard Self.configured else { throw RotationError.serverUnavailable }
        busy = true
        pushTask?.cancel()
        defer { busy = false }
        let id = Self.vaultID(k), token = Self.token(k)
        var deleted = false
        for _ in 0..<3 where !deleted {
            let remote: (version: Int, payload: Data)?
            do { remote = try await Self.getRemote(id: id, token: token) }
            catch SyncError.retired { remote = nil }
            catch { throw RotationError.serverUnavailable }
            guard let remote else { deleted = true; break }   // nothing left on the server
            do { try await Self.retire(id: id, token: token, version: remote.version); deleted = true }
            catch RotationError.changed { continue }          // another device just wrote; read again
        }
        guard deleted else { throw RotationError.changed }
        enabled = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        UserDefaults.standard.removeObject(forKey: Self.versionKey)
        VaultKeychain.delete("syncCheckpoint")
        version = 0
        status = "Off"; state = .off; lastSynced = nil
    }

    private static func retire(id: String, token: String, version: Int) async throws {
        var req = URLRequest(url: base.appendingPathComponent(id))
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["version": version])
        let (_, response) = try await URLSession.shared.data(for: req)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 410: return
        case 409: throw RotationError.changed
        default: throw RotationError.serverUnavailable
        }
    }

    // MARK: Sync

    func schedulePush() {
        guard enabled else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// Runs a full sync and returns only after one has finished, even when another one (the 30-second
    /// pull, a pending push, the sync that turning Sync on starts) is already running. syncNow alone
    /// returns at once in that case, which left callers reading a state from before the sync.
    func syncAndWait(timeout: TimeInterval = 45) async {
        let end = Date().addingTimeInterval(timeout)
        while busy && Date() < end { try? await Task.sleep(nanoseconds: 200_000_000) }
        await syncNow()
    }

    func syncNow() async {
        guard enabled, !busy, let k = store.syncKey else { return }
        guard Self.configured else { status = "No sync server set in this build"; state = .offline; return }
        busy = true; defer { busy = false }
        status = "Fetching the sealed copy"
        if state != .synced { state = .syncing }
        let id = Self.vaultID(k), tok = Self.token(k)
        do {
            // Pull and merge first.
            var remoteCount = 0
            var remotePayload: VaultPayload?
            let fetched = try await Self.getRemote(id: id, token: tok)
            guard stillOnVault(id) else { throw RotationError.changed }
            if let remote = fetched {
                let p = try Self.checkedRemote(version: remote.version, sealed: remote.payload, id: id, key: k)
                try Self.pin(id: id, version: remote.version, sealed: remote.payload)
                version = remote.version
                remoteCount = p.items.count
                remotePayload = p
                status = "Merging \(p.items.count) items"
                store.applyRemote(p)
            } else {
                if try Self.checkpoint(for: id) != nil { throw SyncError.rollback }
                version = 0
            }
            store.touchDevice(Self.thisDevice)
            // Push the merged result, but only when it differs from what the server holds.
            var pushed = false
            for _ in 0..<3 {
                if let rp = remotePayload, Self.fingerprint(store.payload) == Self.fingerprint(rp) { pushed = true; break }
                // Guard: never upload a copy that has lost most of what the server holds
                // (an empty or damaged local vault must not wipe the other devices).
                if remoteCount >= 10, store.payload.items.count * 2 < remoteCount { throw SyncError.wouldEmpty }
                status = "Sealing and uploading"
                var outgoing = store.payload
                outgoing.syncRevision = version + 1
                let sealed = try VaultCrypto.sealPayload(outgoing, key: k)
                let env = try JSONEncoder.vault.encode(RecoveryEnvelope(store.portableEnvelope()))
                let r = try await put(id: id, token: tok, version: version, payload: sealed, envelope: env)
                guard stillOnVault(id) else { throw RotationError.changed }
                if let v = r.newVersion {
                    guard v == version + 1 else { throw SyncError.rollback }
                    try Self.pin(id: id, version: v, sealed: sealed)
                    version = v; pushed = true; break
                }
                if let (v, remoteSealed) = r.conflict {
                    let remote = try Self.checkedRemote(version: v, sealed: remoteSealed, id: id, key: k)
                    try Self.pin(id: id, version: v, sealed: remoteSealed)
                    version = v
                    remoteCount = remote.items.count
                    remotePayload = remote
                    store.applyRemote(remote)
                }
            }
            guard pushed else { throw URLError(.cannotParseResponse) }
            UserDefaults.standard.set(version, forKey: Self.versionKey)
            Diag.log.notice("sync ok id=\(String(id.prefix(6)), privacy: .public) version=\(self.version, privacy: .public) remoteItems=\(remoteCount, privacy: .public) items=\(self.store.payload.items.count, privacy: .public)")
            lastSynced = Date()
            status = "Up to date"
            state = .synced
        } catch let e where { Diag.log.error("sync failed id=\(String(id.prefix(6)), privacy: .public) error=\(String(describing: e), privacy: .public)"); return false }() {
        } catch SyncError.rollback {
            status = "Rollback detected"
            state = .offline
        } catch SyncError.wouldEmpty {
            status = "Sync paused: would remove most items"
            state = .offline
        } catch SyncError.tooLarge {
            status = "Vault too large to sync"
            state = .offline
        } catch SyncError.retired {
            status = "Old vault retired, rejoin from an active device"
            state = .offline
        } catch RotationError.changed {
            status = "Vault changed, retrying"
            state = .syncing
        } catch {
            status = "Offline, will retry"
            state = .offline
        }
    }

    /// Joins with the saved recovery code, then creates a new local master-password wrap.
    static func join(code: String, recoveryCode: String, master: String, store: VaultStore, useBiometrics: Bool,
                     step: (String) -> Void = { _ in }) async throws {
        let id = code.lowercased().filter { $0.isHexDigit }
        guard id.count == 32 else { throw JoinError.badCode }
        step("Finding your vault")
        var req = URLRequest(url: base.appendingPathComponent(id).appendingPathComponent("envelope"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (d, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: d) as? [String: String], let envB64 = obj["envelope"],
              let envData = Data(base64Encoded: envB64) else { throw JoinError.notFound }
        let recovery = try JSONDecoder.vault.decode(RecoveryEnvelope.self, from: envData)
        step("Opening it with your recovery code")
        let k = try Lockout.guarded { try VaultCrypto.unwrap(recovery, recoveryCode: recoveryCode) }
        guard vaultID(k) == id else { throw JoinError.badCode }
        step("Downloading the sealed vault")
        guard let remote = try await getRemote(id: id, token: token(k)) else { throw JoinError.notFound }
        step("Stretching your new master password")
        let env = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.makeEnvelope(vaultKey: k, master: master, recoveryCode: recoveryCode)
        }.value
        step("Merging and saving")
        let payload = try checkedRemote(version: remote.version, sealed: remote.payload, id: id, key: k)
        try store.adopt(envelope: env, key: k, payload: payload, useBiometrics: useBiometrics,
                        checkpoint: checkpointData(id: id, version: remote.version, sealed: remote.payload))
        UserDefaults.standard.set(true, forKey: enabledKey)
        UserDefaults.standard.set(remote.version, forKey: versionKey)
    }

    /// Finishes a QR link (DeviceLink): downloads the synced vault with the received key, wraps the key
    /// with this device's new master password (keeping the vault's recovery-code wrap), and saves it.
    /// Ends in the same state as a typed join. On a device that already has an unlocked vault, its
    /// items are merged in; a locked vault is never replaced.
    /// Sets up this Mac with the vault an iPhone linked by QR code. The Mac keeps the iPhone's key
    /// envelope, so it unlocks with the same master password and recovery code, plus Touch ID if asked.
    static func join(linked a: DeviceLink.Accepted, store: VaultStore, useBiometrics: Bool,
                     step: (String) -> Void = { _ in }) async throws {
        guard store.state == .unlocked || VaultKeychain.vaultPresence() == .missing else { throw VaultError.vaultExists }
        let k = a.key, env = a.envelope
        guard vaultID(k) == a.id else { throw DeviceLink.LinkError.bad }
        step("Downloading your vault")
        guard let remote = try await getRemote(id: a.id, token: token(k)) else { throw JoinError.notFound }
        // The iPhone's own marker of the newest vault it has seen: the server may not hand this new
        // device an older copy, even though it has never synced before.
        if let cp = a.checkpoint, cp.id == a.id, remote.version < cp.version ||
            (remote.version == cp.version && Data(SHA256.hash(data: remote.payload)) != cp.digest) { throw SyncError.rollback }
        step("Saving")
        let payload = try checkedRemote(version: remote.version, sealed: remote.payload, id: a.id, key: k)
        try store.adopt(envelope: env, key: k, payload: payload, useBiometrics: useBiometrics,
                        checkpoint: checkpointData(id: a.id, version: remote.version, sealed: remote.payload))
        UserDefaults.standard.set(true, forKey: enabledKey)
        UserDefaults.standard.set(remote.version, forKey: versionKey)
    }

    enum JoinError: LocalizedError {
        case badCode, notFound
        var errorDescription: String? {
            switch self {
            case .badCode: return "That sync code does not match. Check it on your other device."
            case .notFound: return "No synced vault found for that code."
            }
        }
    }

    // MARK: HTTP

    static func getRemote(id: String, token: String) async throws -> (version: Int, payload: Data)? {
        var req = URLRequest(url: base.appendingPathComponent(id))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (d, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        if code == 410 { throw SyncError.retired }
        guard code == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let v = o["version"] as? Int, let p = (o["payload"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw URLError(.badServerResponse) }
        return (v, p)
    }

    private func put(id: String, token: String, version: Int, payload: Data, envelope: Data) async throws -> (newVersion: Int?, conflict: (Int, Data)?) {
        var req = URLRequest(url: Self.base.appendingPathComponent(id))
        req.httpMethod = "PUT"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["version": version, "payload": payload.base64EncodedString(),
                                                                  "envelope": envelope.base64EncodedString()])
        let (d, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let o = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        if code == 200, let v = o["version"] as? Int { return (v, nil) }
        if code == 413 { throw SyncError.tooLarge }
        if code == 409, let v = o["version"] as? Int, let p = (o["payload"] as? String).flatMap({ Data(base64Encoded: $0) }) { return (nil, (v, p)) }
        throw URLError(.badServerResponse)
    }

    // MARK: Merge

    /// How often an idle device refreshes its "last seen" stamp in the synced vault.
    nonisolated static let deviceStampInterval: TimeInterval = 6 * 3600
    /// Deletion markers older than this are dropped, so the vault does not grow forever. A device that
    /// was offline longer than this can bring a deleted item back.
    nonisolated static let tombstoneDays: Double = 180

    /// True when some item has been in the Trash longer than `VaultItem.trashDays`.
    nonisolated static func expiringTrash(in p: VaultPayload, now: Date) -> Bool {
        let limit = now.addingTimeInterval(-VaultItem.trashDays * 86_400)
        return p.items.contains { ($0.trashed ?? .distantFuture) < limit }
    }

    /// Items in the Trash for more than 30 days become deletion markers, which sync like any delete.
    nonisolated static func expireTrash(_ p: inout VaultPayload, now: Date) {
        let limit = now.addingTimeInterval(-VaultItem.trashDays * 86_400)
        let gone = p.items.filter { ($0.trashed ?? .distantFuture) < limit }
        guard !gone.isEmpty else { return }
        p.items.removeAll { ($0.trashed ?? .distantFuture) < limit }
        var d = p.deleted ?? [:]
        for it in gone { d[it.id.uuidString] = max(now, it.modified) }
        p.deleted = d
    }

    /// A digest of what an upload would put on the server, to tell "changed" from "same". Leaves out
    /// the server revision, and the AI activity log unless asked: a new log entry alone does not cause
    /// an upload, it goes up with the next real change or device stamp. Dates are compared to the
    /// millisecond, and lists whose order does not matter are sorted.
    nonisolated static func fingerprint(_ p: VaultPayload, withLog: Bool = false) -> Data {
        var n = p
        n.syncRevision = nil
        if !withLog { n.aiLog = [] }
        n.items.sort { $0.id.uuidString < $1.id.uuidString }
        n.devices = n.devices?.sorted { $0.id < $1.id }
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        e.dateEncodingStrategy = .custom { d, enc in
            var c = enc.singleValueContainer()
            try c.encode(Int64((d.timeIntervalSince1970 * 1000).rounded()))
        }
        guard var json = try? e.encode(n) else { return Data(UUID().uuidString.utf8) }
        defer { json.resetBytes(in: 0..<json.count) }
        return Data(SHA256.hash(data: json))
    }

    /// Item-level merge: newest edit wins, deletions win over older edits.
    nonisolated static func merge(_ a: VaultPayload, _ b: VaultPayload) -> VaultPayload {
        var out = a
        var tomb = a.deleted ?? [:]
        for (k, v) in b.deleted ?? [:] { tomb[k] = max(tomb[k] ?? .distantPast, v) }
        let oldest = Date().addingTimeInterval(-tombstoneDays * 86_400)
        tomb = tomb.filter { $0.value > oldest }
        var byID = [UUID: VaultItem]()
        for it in a.items + b.items {
            if let cur = byID[it.id], cur.modified >= it.modified { continue }
            byID[it.id] = it
        }
        // "Last used" is not an edit: keep the latest from either side so it syncs too.
        for it in a.items + b.items {
            guard let d = it.lastUsed, var cur = byID[it.id], (cur.lastUsed ?? .distantPast) < d else { continue }
            cur.lastUsed = d; byID[it.id] = cur
        }
        for (id, it) in byID where it.history.count > VaultItem.historyLimit {
            var cur = it; cur.history = Array(it.history.prefix(VaultItem.historyLimit)); byID[id] = cur
        }
        out.items = byID.values.filter { it in (tomb[it.id.uuidString].map { $0 < it.modified } ?? true) }
            .sorted { $0.created < $1.created }
        out.deleted = tomb.isEmpty ? nil : tomb
        expireTrash(&out, now: Date())
        tomb = out.deleted ?? [:]
        out.deleted = tomb.isEmpty ? nil : tomb
        if (b.quickUsernamesChanged ?? .distantPast) > (a.quickUsernamesChanged ?? .distantPast) {
            out.quickUsernames = b.quickUsernames; out.quickUsernamesChanged = b.quickUsernamesChanged
        }
        if (b.masterChanged ?? .distantPast) > (a.masterChanged ?? .distantPast) { out.masterChanged = b.masterChanged }
        if (b.aiEnabledChanged ?? .distantPast) > (a.aiEnabledChanged ?? .distantPast) {
            out.aiEnabled = b.aiEnabled; out.aiEnabledChanged = b.aiEnabledChanged
        }
        var devs = [String: SyncedDevice]()
        for d in (a.devices ?? []) + (b.devices ?? []) { if let c = devs[d.id], c.lastSeen >= d.lastSeen { continue }; devs[d.id] = d }
        out.devices = devs.isEmpty ? nil : Array(devs.values)
        var logs = [UUID: AIEvent]()
        for e in a.aiLog + b.aiLog { logs[e.id] = e }
        out.aiLog = logs.values.sorted { $0.date > $1.date }.prefix(500).map { $0 }
        return out
    }
}
