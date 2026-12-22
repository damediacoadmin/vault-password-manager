import Foundation
import CryptoKit
import Combine
import LocalAuthentication

/// The single source of truth for an unlocked vault. Holds the vault key only while
/// unlocked; `lock()` drops the key and every decrypted item from memory.
@MainActor
final class VaultStore: ObservableObject {
    enum State: Equatable { case empty, locked, unlocked }

    @Published private(set) var state: State = .locked
    @Published private(set) var payload = VaultPayload() {
        didSet { items = payload.items.filter { $0.trashed == nil } }
    }
    /// Everything not in the Trash. Lists, AutoFill, Health, Chrome and Claude only ever see these.
    @Published private(set) var items: [VaultItem] = []
    /// The item just moved to the Trash, for the Undo button. Cleared on lock.
    @Published var lastTrashed: VaultItem?
    @Published var lastError: String?
    /// True after an unlock with the recovery code: the user must set a new master password (and get a
    /// new recovery code) before reaching the vault.
    @Published private(set) var needsNewMaster = false

    private var key: SymmetricKey?
    private var envelope: Envelope?
    var onChange: ((VaultPayload) -> Void)?

    /// The app, both AutoFill extensions and the Mac helpers each keep their own copy of the vault in
    /// memory. `loadedTag` is the revision tag of the sealed vault this process last read or wrote, and
    /// `base` the payload it held, so a write can tell whether another process saved in between and merge
    /// that work in instead of overwriting it.
    private var loadedTag: Data?
    private var loadedSlot = 0
    private var base = VaultPayload()
    private var changeObserver: NSObjectProtocol?

    init() {
        reloadState()
        VaultChangeSignal.startForwarding()
        changeObserver = NotificationCenter.default.addObserver(forName: .vaultChangedElsewhere, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadState() }
        }
    }

    /// While locked: only a definite "not found" from the Keychain means there is no vault. Any other
    /// answer (such as a locked screen making the Keychain unavailable) keeps the vault locked, so the
    /// app never shows first-run setup over a real vault.
    /// While unlocked: picks up what another process (AutoFill, another window) saved since this one
    /// last read the vault. Called when the app comes to the front and when another process signals a write.
    func reloadState() {
        guard let k = key else {
            state = VaultKeychain.vaultPresence() == .missing ? .empty : .locked
            return
        }
        guard state == .unlocked, let stored = try? VaultKeychain.readVault(),
              stored.tag != loadedTag || stored.slot != loadedSlot else { return }
        guard let theirs = try? VaultCrypto.openPayload(stored.sealed, key: k) else {
            // Another process installed a new vault key (rotation, join, recovery): this copy is stale.
            lock(); return
        }
        payload = Self.mergeLocal(stored: theirs, mine: payload, base: base)
        base = theirs; loadedTag = stored.tag; loadedSlot = stored.slot
        onChange?(payload)
        onPersist?()   // let sync carry a login saved by AutoFill to the other devices
    }

    /// Items in the Trash, newest first.
    var trashedItems: [VaultItem] {
        payload.items.filter { $0.trashed != nil }.sorted { ($0.trashed ?? .distantPast) > ($1.trashed ?? .distantPast) }
    }
    var hasBiometrics: Bool { (try? loadEnvelope())?.bioWrap != nil }

    // MARK: Setup and unlock

    /// Creates a brand new vault. Returns the recovery code to show the user once.
    func create(master: String, useBiometrics: Bool) throws -> String {
        // Never write a new vault over an existing one, or over one the Keychain can't see right now.
        guard VaultKeychain.vaultPresence() == .missing else { reloadState(); throw VaultError.vaultExists }
        let k = SymmetricKey(size: .bits256)
        let code = VaultCrypto.newRecoveryCode()
        var env = try VaultCrypto.makeEnvelope(vaultKey: k, master: master, recoveryCode: code)
        if useBiometrics, VaultCrypto.biometryAvailable { try VaultCrypto.addBiometrics(&env, vaultKey: k) }
        try installNew(key: k, envelope: env)
        return code   // state flips to .unlocked in finishSetup(), after the Recovery Kit is shown
    }

    /// The real stages of making a vault, reported as each one starts so setup can show the work.
    enum CreateStep: Int, CaseIterable { case stretch, enclave, save }

    /// Same as `create(master:useBiometrics:)`, with the slow password stretching moved off the main thread
    /// so the screen can show each real step as it happens. No step is padded or delayed.
    func create(master: String, useBiometrics: Bool, step: (CreateStep) -> Void) async throws -> String {
        guard VaultKeychain.vaultPresence() == .missing else { reloadState(); throw VaultError.vaultExists }
        let k = SymmetricKey(size: .bits256)
        let code = VaultCrypto.newRecoveryCode()
        step(.stretch)
        var env = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.makeEnvelope(vaultKey: k, master: master, recoveryCode: code)
        }.value
        if useBiometrics, VaultCrypto.biometryAvailable {
            step(.enclave)
            try VaultCrypto.addBiometrics(&env, vaultKey: k)
        }
        step(.save)
        guard VaultKeychain.vaultPresence() == .missing else { reloadState(); throw VaultError.vaultExists }
        try installNew(key: k, envelope: env)
        return code
    }

    private func installNew(key k: SymmetricKey, envelope env: Envelope) throws {
        key = k
        envelope = env
        payload = VaultPayload()
        base = VaultPayload(); loadedTag = nil; loadedSlot = try VaultKeychain.activeSlotIndex()
        try VaultKeychain.write("envelope", JSONEncoder.vault.encode(env))
        try commit(payload)
    }

    /// Master-password unlock with the password stretching off the main thread, so the lock screen
    /// can show that work instead of freezing. Same lockout rules as `unlock(master:)`.
    func unlockAsync(master: String) async throws {
        let env = try loadEnvelope()
        try Lockout.begin()
        let k = try await Task.detached(priority: .userInitiated) { try VaultCrypto.unwrap(env, master: master) }.value
        Lockout.reset()
        try finishUnlock(k)
    }

    func finishSetup() { if key != nil { state = .unlocked } }

    private func loadEnvelope() throws -> Envelope {
        if let e = envelope { return e }
        guard let d = try VaultKeychain.read("envelope") else { throw VaultError.noVault }
        let e = try JSONDecoder.vault.decode(Envelope.self, from: d)
        envelope = e
        return e
    }

    func unlock(master: String) throws {
        let env = try loadEnvelope()
        try finishUnlock(Lockout.guarded { try VaultCrypto.unwrap(env, master: master) })
    }

    func unlock(recoveryCode: String) throws {
        let env = try loadEnvelope()
        try finishUnlock(Lockout.guarded { try VaultCrypto.unwrap(env, recoveryCode: recoveryCode) })
        needsNewMaster = true
    }

    /// After a recovery-code unlock in this session: sets a new master password and a NEW recovery code
    /// (the old code stops opening this device's vault), keeping Face ID / Touch ID. Returns the new code
    /// to show once. The vault stays behind the required step until `finishRecovery()`.
    func resetMasterAfterRecovery(new master: String) async throws -> String {
        guard needsNewMaster, let k = key, state == .unlocked else { throw VaultError.noVault }
        let old = try loadEnvelope()
        let code = VaultCrypto.newRecoveryCode()
        var env = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.makeEnvelope(vaultKey: k, master: master, recoveryCode: code)
        }.value
        env.bioKey = old.bioKey; env.bioEphemeral = old.bioEphemeral; env.bioWrap = old.bioWrap
        guard key != nil, state == .unlocked else { throw VaultError.noVault }
        try VaultKeychain.write("envelope", JSONEncoder.vault.encode(env))
        envelope = env
        noteMasterChanged()
        onPersist?()   // sync publishes the new recovery wrap with the next upload
        return code
    }

    /// Called once the new recovery code has been shown and acknowledged.
    func finishRecovery() { needsNewMaster = false }

    /// A restore opened with the recovery code: the user must set a new master password next.
    func requireNewMaster() { if state == .unlocked { needsNewMaster = true } }

    /// Merges another copy of this vault in (a restored backup) with the sync rules: newest edit per
    /// item wins, deletions stick, nothing is duplicated.
    func mergeIn(_ other: VaultPayload) { mutate { $0 = Sync.merge($0, other) } }

    func unlockWithBiometrics(reason: String = "Unlock your vault") throws {
        let env = try loadEnvelope()
        try finishUnlock(VaultCrypto.unwrapWithBiometrics(env, reason: reason))
    }

    private func finishUnlock(_ k: SymmetricKey) throws {
        guard let stored = try VaultKeychain.readVault() else { throw VaultError.noVault }
        payload = try VaultCrypto.openPayload(stored.sealed, key: k)
        base = payload; loadedTag = stored.tag; loadedSlot = stored.slot
        key = k
        state = .unlocked
        // Items that sat in the Trash for 30 days are deleted for good.
        if Sync.expiringTrash(in: payload, now: Date()) { mutate { Sync.expireTrash(&$0, now: Date()) } }
        let id = Sync.vaultID(k)
        let pinned = (try? VaultKeychain.readCheckpoint()).flatMap { try? JSONDecoder().decode(SyncCheckpoint.self, from: $0) }
        Diag.log.notice("unlock items=\(self.payload.items.count, privacy: .public) deleted=\(self.payload.deleted?.count ?? 0, privacy: .public) id=\(String(id.prefix(6)), privacy: .public) pinnedID=\(String((pinned?.id ?? "none").prefix(6)), privacy: .public) pinnedVersion=\(pinned?.version ?? -1, privacy: .public)")
    }

    func lock() {
        key = nil
        OpenedFile.clearAll()   // opened copies of files never outlive the unlocked vault
        lastTrashed = nil
        needsNewMaster = false
        payload = VaultPayload()
        base = VaultPayload(); loadedTag = nil
        envelope = nil
        state = VaultKeychain.vaultPresence() == .missing ? .empty : .locked
    }

    // MARK: Settings

    func setBiometrics(_ on: Bool) throws {
        guard let k = key else { return }
        var env = try loadEnvelope()
        if on { try VaultCrypto.addBiometrics(&env, vaultKey: k) } else { VaultCrypto.removeBiometrics(&env) }
        envelope = env
        try VaultKeychain.write("envelope", JSONEncoder.vault.encode(env))
        objectWillChange.send()
    }

    func changeMaster(current: String, new: String) throws {
        var env = try loadEnvelope()
        let k = try Lockout.guarded { try VaultCrypto.unwrap(env, master: current) }
        try VaultCrypto.rewrapPassword(&env, vaultKey: k, master: new)
        envelope = env
        try VaultKeychain.write("envelope", JSONEncoder.vault.encode(env))
        noteMasterChanged()
    }

    /// Synced stamp: a linked Chrome stops accepting the old master password and asks for the QR code.
    private func noteMasterChanged() { if state == .unlocked { mutate { $0.masterChanged = Date() } } }

    /// Same as `changeMaster`, with both password stretches off the main thread.
    func changeMasterAsync(current: String, new: String) async throws {
        let start = try loadEnvelope()
        try Lockout.begin()
        let env = try await Task.detached(priority: .userInitiated) { () throws -> Envelope in
            var e = start
            let k = try VaultCrypto.unwrap(e, master: current)
            try VaultCrypto.rewrapPassword(&e, vaultKey: k, master: new)
            return e
        }.value
        Lockout.reset()
        envelope = env
        try VaultKeychain.write("envelope", JSONEncoder.vault.encode(env))
        noteMasterChanged()
    }

    /// Proves the owner is here before a destructive step: Face ID / Touch ID when set up, else the
    /// master password (with the wrong-try limits).
    func confirmOwner(reason: String) async -> Bool {
        guard hasBiometrics else { return false }
        let ctx = LAContext()
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) ?? false
    }

    func verifyMaster(_ master: String) throws {
        guard let current = key, state == .unlocked else { throw VaultError.noVault }
        let env = try loadEnvelope()
        let unwrapped = try Lockout.guarded { try VaultCrypto.unwrap(env, master: master) }
        guard unwrapped.withUnsafeBytes({ Data($0) }) == current.withUnsafeBytes({ Data($0) })
        else { throw VaultError.wrongPassword }
    }

    /// Same check as `verifyMaster`, with the password stretching off the main thread so the screen
    /// stays responsive. Same wrong-try limits.
    func verifyMasterAsync(_ master: String) async throws {
        guard let current = key, state == .unlocked else { throw VaultError.noVault }
        let env = try loadEnvelope()
        try Lockout.begin()
        let unwrapped = try await Task.detached(priority: .userInitiated) { try VaultCrypto.unwrap(env, master: master) }.value
        Lockout.reset()
        guard unwrapped.withUnsafeBytes({ Data($0) }) == current.withUnsafeBytes({ Data($0) })
        else { throw VaultError.wrongPassword }
    }

    func setAutoLock(_ seconds: Int) {
        UserDefaults.standard.set(seconds, forKey: "autoLockSeconds")
        mutate { $0.autoLockSeconds = seconds; $0.autoLockChanged = Date() }
    }

    static var autoLockSeconds: Int { UserDefaults.standard.object(forKey: "autoLockSeconds") as? Int ?? 60 }
    func setAIEnabled(_ on: Bool) { mutate { $0.aiEnabled = on; $0.aiEnabledChanged = Date() } }

    // MARK: Items

    func upsert(_ item: VaultItem) {
        mutate { p in
            var it = item
            it.modified = Date()
            if let i = p.items.firstIndex(where: { $0.id == item.id }) { p.items[i] = it } else { p.items.append(it) }
        }
    }

    /// Moves an item to the Trash. It syncs as trashed and can be restored for 30 days.
    func delete(_ id: UUID) {
        guard let it = items.first(where: { $0.id == id }) else { return }
        let now = Date()
        mutate { p in
            if let i = p.items.firstIndex(where: { $0.id == id }) { p.items[i].trashed = now; p.items[i].modified = now }
        }
        lastTrashed = it
    }

    /// Brings an item back from the Trash.
    func restore(_ id: UUID) {
        mutate { p in
            if let i = p.items.firstIndex(where: { $0.id == id }) { p.items[i].trashed = nil; p.items[i].modified = Date() }
        }
        if lastTrashed?.id == id { lastTrashed = nil }
    }

    /// Deletes an item for good, leaving a marker so the deletion syncs.
    func deleteNow(_ id: UUID) {
        mutate { p in
            p.items.removeAll { $0.id == id }
            var d = p.deleted ?? [:]; d[id.uuidString] = Date(); p.deleted = d
        }
        if lastTrashed?.id == id { lastTrashed = nil }
    }

    func emptyTrash() {
        let ids = trashedItems.map(\.id)
        guard !ids.isEmpty else { return }
        mutate { p in
            let now = Date()
            p.items.removeAll { ids.contains($0.id) }
            var d = p.deleted ?? [:]; for id in ids { d[id.uuidString] = now }; p.deleted = d
        }
        lastTrashed = nil
    }

    func setQuickUsernames(_ list: [String]) {
        mutate { $0.quickUsernames = list; $0.quickUsernamesChanged = Date() }
    }

    /// Your saved emails and usernames first, then the ones you use most.
    func usernameSuggestions(limit: Int = 8) -> [String] {
        var out = (payload.quickUsernames ?? []).filter { !$0.isEmpty }
        var count = [String: Int]()
        for it in items where it.kind == .login && !it.username.isEmpty { count[it.username, default: 0] += 1 }
        for (u, _) in count.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }) where !out.contains(u) {
            out.append(u)
        }
        return Array(out.prefix(limit))
    }

    func toggleFavorite(_ id: UUID) {
        mutate { p in if let i = p.items.firstIndex(where: { $0.id == id }) { p.items[i].favorite.toggle(); p.items[i].modified = Date() } }
    }

    func markUsed(_ id: UUID) {
        mutate { p in if let i = p.items.firstIndex(where: { $0.id == id }) { p.items[i].lastUsed = Date() } }
    }

    func add(_ new: [VaultItem]) { mutate { $0.items.append(contentsOf: new) } }

    /// Saves a reviewed import: new items are added, matched items get only their missing pieces.
    func apply(_ plan: ImportPlan) {
        mutate { p in
            for u in plan.updated { if let i = p.items.firstIndex(where: { $0.id == u.id }) { p.items[i] = u } }
            p.items.append(contentsOf: plan.new)
        }
    }

    func log(_ e: AIEvent) {
        mutate { p in
            if let i = p.aiLog.firstIndex(where: { $0.id == e.id }) { p.aiLog[i] = e } else { p.aiLog.insert(e, at: 0) }
            if p.aiLog.count > 500 { p.aiLog.removeLast(p.aiLog.count - 500) }
        }
    }

    /// Saves a new passkey on the login for that site, creating the login if needed.
    func addPasskey(_ pk: Passkey) {
        mutate { p in
            if let i = p.items.firstIndex(where: { $0.kind == .login && $0.urls.contains { Domain.matches(saved: $0, requested: pk.rpID) }
                                                     && ($0.username == pk.userName || $0.username.isEmpty) }) {
                p.items[i].passkeys = (p.items[i].passkeys ?? []) + [pk]
                if p.items[i].username.isEmpty { p.items[i].username = pk.userName }
                p.items[i].modified = Date()
            } else {
                var it = VaultItem(kind: .login, title: Domain.base(pk.rpID), username: pk.userName, urls: [pk.rpID])
                it.passkeys = [pk]
                p.items.append(it)
            }
        }
    }

    /// Removes one passkey from an item. The site keeps its copy of the public key, so signing in with
    /// that passkey simply stops working; the login's password is not touched.
    func renamePasskey(_ credentialID: Data, in itemID: UUID, to name: String) {
        let t = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        mutate { p in
            guard let i = p.items.firstIndex(where: { $0.id == itemID }),
                  let k = p.items[i].passkeys?.firstIndex(where: { $0.credentialID == credentialID }) else { return }
            p.items[i].passkeys?[k].label = t.isEmpty ? nil : t
            p.items[i].modified = Date()
        }
    }

    func removePasskey(_ credentialID: Data, from itemID: UUID) {
        mutate { p in
            guard let i = p.items.firstIndex(where: { $0.id == itemID }) else { return }
            let left = (p.items[i].passkeys ?? []).filter { $0.credentialID != credentialID }
            p.items[i].passkeys = left.isEmpty ? nil : left
            p.items[i].modified = Date()
        }
    }

    /// True when the site asked not to make a new passkey because you already have one of these with
    /// Vault (WebAuthn excludeCredentials).
    func hasExcludedPasskey(rpID: String, excluded: [Data]) -> Bool {
        !excluded.isEmpty && passkeys(for: rpID).contains { excluded.contains($0.credentialID) }
    }

    func passkeys(for rpID: String) -> [Passkey] {
        items.flatMap { $0.passkeys ?? [] }.filter { $0.rpID.lowercased() == rpID.lowercased() }
    }

    func logins(for site: String) -> [VaultItem] {
        items.filter { $0.kind == .login && $0.urls.contains { Domain.matches(saved: $0, requested: site) } }
    }

    // MARK: Sync hooks (see Sync.swift)

    var syncKey: SymmetricKey? { key }
    var onPersist: (() -> Void)?

    /// Envelope without this device's Face ID / Touch ID wrap, safe to store as ciphertext elsewhere.
    func portableEnvelope() throws -> Envelope {
        var e = try loadEnvelope()
        VaultCrypto.removeBiometrics(&e)
        return e
    }

    /// Replaces local state with a vault fetched from another device (already unlocked by the caller).
    func adopt(envelope remoteEnvelope: Envelope, key k: SymmetricKey, payload remote: VaultPayload,
               useBiometrics: Bool, checkpoint: Data? = nil) throws {
        var env = remoteEnvelope
        if useBiometrics, VaultCrypto.biometryAvailable { try VaultCrypto.addBiometrics(&env, vaultKey: k) }
        let local = state == .unlocked ? payload : nil
        let joined = local.map { Sync.merge(remote, $0) } ?? remote
        let tag = Self.makeTag(after: loadedTag)
        try VaultKeychain.rotateVault(envelope: JSONEncoder.vault.encode(env),
                                     sealed: VaultCrypto.sealPayload(joined, key: k), checkpoint: checkpoint, tag: tag)
        key = k; self.envelope = env; payload = joined
        base = joined; loadedTag = tag; loadedSlot = try VaultKeychain.activeSlotIndex()
        state = .unlocked
        VaultChangeSignal.post()
        onChange?(payload)
    }

    func installRotation(key newKey: SymmetricKey, envelope newEnvelope: Envelope, payload newPayload: VaultPayload,
                         checkpoint: Data?) throws {
        guard state == .unlocked, key != nil else { throw VaultError.noVault }
        let tag = Self.makeTag(after: loadedTag)
        try VaultKeychain.rotateVault(envelope: JSONEncoder.vault.encode(newEnvelope),
                                     sealed: VaultCrypto.sealPayload(newPayload, key: newKey),
                                     checkpoint: checkpoint, tag: tag)
        key = newKey; envelope = newEnvelope; payload = newPayload
        base = newPayload; loadedTag = tag; loadedSlot = try VaultKeychain.activeSlotIndex()
        VaultChangeSignal.post()
        onChange?(payload)
    }

    /// Records this device as seen without triggering another sync. Only when the last stamp is older
    /// than `Sync.deviceStampInterval` (or the name changed), so an idle device does not change the
    /// vault on every poll.
    func touchDevice(_ d: SyncedDevice) {
        guard key != nil else { return }
        if let mine = payload.devices?.first(where: { $0.id == d.id }), mine.name == d.name, mine.platform == d.platform,
           d.lastSeen.timeIntervalSince(mine.lastSeen) < Sync.deviceStampInterval { return }
        var next = payload
        var list = next.devices ?? []
        list.removeAll { $0.id == d.id }
        list.append(d)
        next.devices = list
        do { try commit(next) } catch { payload = next; lastError = error.localizedDescription }
    }

    func applyRemote(_ remote: VaultPayload) {
        guard key != nil else { return }
        let next = Sync.merge(payload, remote)
        // Nothing new from the server: no Keychain write.
        guard Sync.fingerprint(next, withLog: true) != Sync.fingerprint(payload, withLog: true) else { return }
        do { try commit(next) } catch { payload = next; lastError = error.localizedDescription }
        adoptSyncedAutoLock()
        onChange?(payload)
    }

    /// A Lock After choice made on another iPhone, newer than this one's, takes effect here too.
    func adoptSyncedAutoLock() {
        guard payload.autoLockChanged != nil, payload.autoLockSeconds != Self.autoLockSeconds,
              [0, 60, 300, 900, 3600].contains(payload.autoLockSeconds) else { return }
        UserDefaults.standard.set(payload.autoLockSeconds, forKey: "autoLockSeconds")
    }

    private func mutate(_ f: (inout VaultPayload) -> Void) {
        guard key != nil else { return }
        var next = payload
        f(&next)
        // On a failed save the change stays on screen with the error, and the next save carries it.
        do { try commit(next) } catch { payload = next; lastError = error.localizedDescription }
        onChange?(payload)
        onPersist?()
    }

    /// The only way the sealed vault is written. Compare-and-swap on the Keychain item's revision tag:
    /// if another process (an AutoFill extension saving a login or passkey, the Mac helpers, another
    /// app window) wrote since this one last read, re-read its vault, merge it with ours (per item the
    /// newest edit wins, deletions stick) and try again. Nothing another process saved is overwritten.
    private func commit(_ proposed: VaultPayload) throws {
        guard let k = key else { throw VaultError.noVault }
        var next = proposed
        for _ in 0..<8 {
            let tag = Self.makeTag(after: loadedTag)
            let sealed = try VaultCrypto.sealPayload(next, key: k)
            switch try VaultKeychain.writeVault(sealed, expected: loadedTag, newTag: tag, slot: loadedSlot) {
            case .written:
                loadedTag = tag; base = next; payload = next
                VaultChangeSignal.post()
                return
            case .conflict:
                guard let stored = try VaultKeychain.readVault() else { throw VaultError.noVault }
                guard let theirs = try? VaultCrypto.openPayload(stored.sealed, key: k) else { throw VaultError.changedElsewhere }
                next = Self.mergeLocal(stored: theirs, mine: next, base: base)
                base = theirs; loadedTag = stored.tag; loadedSlot = stored.slot
            }
        }
        throw VaultError.writeConflict
    }

    /// Revision tags count up ("12:UUID"), so every write gets a new, never-repeated tag.
    nonisolated static func makeTag(after previous: Data?) -> Data {
        let last = previous.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: ":").first.flatMap { Int($0) } ?? 0
        return Data("\(last + 1):\(UUID().uuidString)".utf8)
    }

    /// Merges what this process holds (`mine`) into what another process saved (`stored`). Items follow
    /// the sync rules (newest edit wins, deletions win over older edits). Settings keep a change this
    /// process made since `base` (what it last read), otherwise the stored value.
    nonisolated static func mergeLocal(stored: VaultPayload, mine: VaultPayload, base: VaultPayload) -> VaultPayload {
        var out = Sync.merge(stored, mine)
        var used = [UUID: Date]()
        for it in stored.items + mine.items { if let d = it.lastUsed { used[it.id] = max(used[it.id] ?? d, d) } }
        for i in out.items.indices { if let d = used[out.items[i].id] { out.items[i].lastUsed = d } }
        if mine.aiEnabled != base.aiEnabled || mine.aiEnabledChanged != base.aiEnabledChanged {
            if (mine.aiEnabledChanged ?? .distantPast) >= (out.aiEnabledChanged ?? .distantPast) {
                out.aiEnabled = mine.aiEnabled; out.aiEnabledChanged = mine.aiEnabledChanged
            }
        }
        if mine.autoLockSeconds != base.autoLockSeconds { out.autoLockSeconds = mine.autoLockSeconds }
        if mine.syncRevision != base.syncRevision { out.syncRevision = mine.syncRevision }
        out.version = max(stored.version, mine.version)
        return out
    }

    /// Erases the vault from this device. Used only from Settings, after Face ID / Touch ID or the
    /// master password and a confirmation. Also removes everything that belonged to it: the sync
    /// setting, device ID and version, the wrong-try count, generator options, the AutoFill trace and
    /// last pick, and the logins listed for the system's AutoFill suggestions.
    func eraseEverything() {
        VaultKeychain.eraseVault()   // both slots and the slot record, which holds the sync checkpoint
        for k in ["syncCheckpoint", "lockout", "genOptions", "afTrace", "lastPick"] { VaultKeychain.delete(k) }
        for k in [Sync.versionKey, Sync.enabledKey, Sync.deviceIDKey, Sync.customServerKey, Sync.signupCodeKey, "autoLockSeconds", SiteIcons.settingKey] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        CredentialIdentities.clear()
        ChunkCache.eraseAll()
        OpenedFile.clearAll()
        SiteIcons.shared.forgetAll()
        key = nil; envelope = nil; payload = VaultPayload(); state = .empty; needsNewMaster = false
        base = VaultPayload(); loadedTag = nil; loadedSlot = 0
        VaultChangeSignal.post()
    }
}

extension Notification.Name {
    /// Posted on the main queue when another Vault process saved the vault.
    static let vaultChangedElsewhere = Notification.Name("VaultChangedElsewhere")
}

/// Cross-process "the vault was saved" signal. The app and its extensions share only a Keychain access
/// group (no app group), so they tell each other through a Darwin notification, which carries no data.
enum VaultChangeSignal {
    static let name = TestMode.isOn ? "com.damediaco.vault.changed.test" : "com.damediaco.vault.changed"
    private final class Token {}
    private static let token = Token()
    private static var started = false

    static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }

    static func startForwarding() {
        guard !started else { return }
        started = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        Unmanaged.passUnretained(token).toOpaque(),
                                        { _, _, _, _, _ in
                                            DispatchQueue.main.async { NotificationCenter.default.post(name: .vaultChangedElsewhere, object: nil) }
                                        }, name as CFString, nil, .deliverImmediately)
    }
}

/// Time that cannot be set back: seconds since the device started (sleep included), plus an ID for
/// this start, so a restart is noticed.
enum BootClock {
    static func seconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    static let sessionID: String = {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buf, &size, nil, 0) == 0 { return String(cString: buf) }
        }
        var tv = timeval(), len = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &tv, &len, nil, 0)
        return "boot-\(tv.tv_sec)"
    }()
}

/// Slows down password and recovery-code guessing on this device: after 5 wrong tries, each further
/// try must wait 30 seconds, then 1, 5 and 15 minutes. Kept in the Keychain so reinstalling the app or
/// clearing its settings does not reset it. Fails closed: if the counter cannot be read or saved, no
/// try is allowed. Only a counter that is genuinely absent means zero wrong tries.
///
/// The wait is measured on the device's boot clock, so changing the date and time does not shorten
/// it. After a restart (boot clock starts over) the wall clock is used, and a clock set back before
/// the last wrong try counts as no time passed: still locked.
enum Lockout {
    private struct State: Codable {
        var fails = 0
        var until: Date = .distantPast     // for display and older versions
        var at: Date?                      // wall clock at the last wrong try
        var boot: String?                  // boot session of the last wrong try
        var mono: Double?                  // boot clock at the last wrong try
    }

    #if DEBUG
    /// Tests only: stand-ins for the clocks.
    static var wallNow: () -> Date = { Date() }
    static var monoNow: () -> Double = { BootClock.seconds() }
    static var bootID: () -> String = { BootClock.sessionID }
    #else
    private static let wallNow: () -> Date = { Date() }
    private static let monoNow: () -> Double = { BootClock.seconds() }
    private static let bootID: () -> String = { BootClock.sessionID }
    #endif

    static func delay(after fails: Int) -> TimeInterval {
        fails < 5 ? 0 : ([5: 30, 6: 60, 7: 300] as [Int: TimeInterval])[fails] ?? 900
    }

    /// Seconds still to wait before the next try.
    private static func remaining(_ s: State) -> TimeInterval {
        let wait = delay(after: s.fails)
        guard wait > 0 else { return 0 }
        if s.boot == bootID(), let mono = s.mono { return wait - (monoNow() - mono) }
        if let at = s.at {
            let passed = wallNow().timeIntervalSince(at)
            return passed < 0 ? wait : wait - passed      // clock set back: no time has passed
        }
        return s.until.timeIntervalSince(wallNow())       // saved by an older version
    }

    #if DEBUG
    /// Tests only: make every counter save fail, as an unwritable Keychain would.
    static var failSavesForTesting = false
    #endif

    private static func load() throws -> State {
        let data: Data?
        do { data = try VaultKeychain.read("lockout") } catch { throw VaultError.lockoutUnavailable }
        guard let data else { return State() }
        guard let s = try? JSONDecoder().decode(State.self, from: data) else { throw VaultError.lockoutUnavailable }
        return s
    }

    private static func save(_ s: State) throws {
        #if DEBUG
        if failSavesForTesting { throw VaultError.lockoutUnavailable }
        #endif
        do { try VaultKeychain.write("lockout", JSONEncoder().encode(s)) } catch { throw VaultError.lockoutUnavailable }
    }

    static func check() throws {
        let wait = remaining(try load())
        if wait > 0 { throw LockedOut(seconds: Int(wait.rounded(.up))) }
    }

    static func fail() throws {
        var s = try load()
        s.fails += 1
        let now = wallNow()
        s.at = now; s.boot = bootID(); s.mono = monoNow()
        s.until = now.addingTimeInterval(delay(after: s.fails))
        try save(s)
    }

    /// Starts one password or recovery-code try. The try is counted as wrong before it is made and the
    /// count is cleared only on success, so stopping the app mid-try cannot skip the count, and a counter
    /// that cannot be saved stops the try instead of allowing unlimited guesses.
    static func begin() throws {
        try check()
        try fail()
    }

    /// One password or recovery-code check under the lockout rules (see `begin()`).
    static func guarded<T>(_ attempt: () throws -> T) throws -> T {
        try begin()
        let value = try attempt()
        reset()
        return value
    }

    static func reset() { VaultKeychain.delete("lockout") }

    struct LockedOut: LocalizedError {
        let seconds: Int
        var errorDescription: String? {
            seconds < 90 ? String(localized: "Too many wrong tries. Wait \(seconds) seconds.") : String(localized: "Too many wrong tries. Wait \(seconds / 60 + 1) minutes.")
        }
    }
}
