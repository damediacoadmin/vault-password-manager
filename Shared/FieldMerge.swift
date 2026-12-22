import Foundation
import CryptoKit

/// Field-level merge for sync (backlog P4-3). NOT used by sync yet: it is built and tested here so the
/// design can be reviewed before it changes how devices merge. Today sync keeps the newer copy of a
/// whole item (last writer wins). With this, an edit to the password on the iPhone and an edit to the
/// notes on the Mac, made while offline, would both survive.
///
/// How it works. After every successful sync a device keeps a fingerprint of each item as synced:
/// one short keyed hash per part of the item (title, username, password, websites...). On the next
/// merge, a part whose hash still matches the fingerprint was not changed on that side, so the other
/// side's value is taken. When both sides changed the same part, the newer item wins that part, as
/// today. The hashes are keyed with a key derived from the vault key, so the fingerprint file reveals
/// nothing about the values, even a guessable PIN.
enum FieldMerge {
    /// The parts of an item that merge independently. Password, its change date and its history move
    /// together so the history always describes the password that is kept.
    enum Part: String, CaseIterable, Codable {
        case title, username, password, urls, otp, notes, fields, collection, tags, favorite, aiAllowed, passkeys, files, trashed
    }

    typealias Fingerprint = [UUID: [Part: Data]]

    static func fingerprintKey(vaultKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: vaultKey, info: Data("vault-field-merge-v1".utf8), outputByteCount: 32)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys; e.dateEncodingStrategy = .secondsSince1970; return e
    }()

    private static func value(_ it: VaultItem, _ p: Part) -> Data {
        func enc<T: Encodable>(_ v: T) -> Data { (try? encoder.encode([v])) ?? Data() }
        switch p {
        case .title: return enc(it.title)
        case .username: return enc(it.username)
        case .password: return enc(it.password)
        case .urls: return enc(it.urls)
        case .otp: return enc(it.otp)
        case .notes: return enc(it.notes)
        case .fields: return enc(it.fields)
        case .collection: return enc(it.collection)
        case .tags: return enc(it.tags ?? [])
        case .favorite: return enc(it.favorite)
        case .aiAllowed: return enc(it.aiAllowed)
        case .passkeys: return enc(it.passkeys ?? [])
        case .files: return enc(it.attachments ?? [])
        case .trashed: return enc(it.trashed)
        }
    }

    static func hash(_ it: VaultItem, _ p: Part, key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: value(it, p), using: key)).prefix(12)
    }

    static func fingerprint(_ items: [VaultItem], key: SymmetricKey) -> Fingerprint {
        var out = Fingerprint()
        for it in items { out[it.id] = Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0, hash(it, $0, key: key)) }) }
        return out
    }

    /// Merges two copies of one item. `base` is the fingerprint of the item at the last sync; without
    /// it (a new item, or a device that never synced with fingerprints) the newer copy wins, as today.
    static func merge(_ a: VaultItem, _ b: VaultItem, base: [Part: Data]?, key: SymmetricKey) -> VaultItem {
        let (newer, older) = a.modified >= b.modified ? (a, b) : (b, a)
        guard let base else { return newer }
        var out = newer
        for p in Part.allCases {
            let changedNewer = hash(newer, p, key: key) != base[p]
            let changedOlder = hash(older, p, key: key) != base[p]
            // Only the older side changed this part: keep its edit.
            if changedOlder && !changedNewer { take(p, from: older, into: &out) }
        }
        // Old passwords from both sides are kept, newest first, without repeats. When both sides set a
        // new password, the one that lost goes into history too, so it can still be found.
        var seen = Set<String>()
        var both = newer.history + older.history
        for side in [newer, older] where !side.password.isEmpty && side.password != out.password {
            both.append(PasswordChange(password: side.password, changed: side.passwordChanged))
        }
        both.sort { $0.changed > $1.changed }
        out.history = Array(both.filter { $0.password != out.password && seen.insert($0.password).inserted }.prefix(VaultItem.historyLimit))
        out.modified = max(a.modified, b.modified)
        out.lastUsed = [a.lastUsed, b.lastUsed].compactMap { $0 }.max()
        return out
    }

    private static func take(_ p: Part, from src: VaultItem, into out: inout VaultItem) {
        switch p {
        case .title: out.title = src.title
        case .username: out.username = src.username
        case .password: out.password = src.password; out.passwordChanged = src.passwordChanged
        case .urls: out.urls = src.urls
        case .otp: out.otp = src.otp
        case .notes: out.notes = src.notes
        case .fields: out.fields = src.fields
        case .collection: out.collection = src.collection
        case .tags: out.tags = src.tags
        case .favorite: out.favorite = src.favorite
        case .aiAllowed: out.aiAllowed = src.aiAllowed
        case .passkeys: out.passkeys = src.passkeys
        case .files: out.attachments = src.attachments
        case .trashed: out.trashed = src.trashed
        }
    }
}
