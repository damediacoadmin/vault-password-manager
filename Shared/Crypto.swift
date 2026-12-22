import Foundation
import CryptoKit
import CommonCrypto
import LocalAuthentication
import Security

/// How the random vault key is locked. Stored in the Keychain next to the sealed vault.
/// None of these fields is secret on its own: each wrap is AES-GCM ciphertext.
struct Envelope: Codable {
    var version = 1
    var salt: Data
    var iterations: Int
    var passwordWrap: Data          // vault key sealed with PBKDF2(master password)
    var recoveryWrap: Data          // vault key sealed with HKDF(recovery code)
    var bioKey: Data?               // Secure Enclave key handle (useless off this device)
    var bioEphemeral: Data?         // ephemeral public key for the ECDH wrap
    var bioWrap: Data?              // vault key sealed with ECDH(Secure Enclave key)
}

/// The only key wrap that sync may publish. Its recovery code has about 148 bits of entropy.
struct RecoveryEnvelope: Codable {
    var version: Int
    var salt: Data
    var recoveryWrap: Data

    init(_ envelope: Envelope) {
        version = envelope.version
        salt = envelope.salt
        recoveryWrap = envelope.recoveryWrap
    }
}

enum VaultError: LocalizedError {
    case wrongPassword, wrongRecoveryCode, noVault, corrupt, biometryUnavailable, biometryNotNow, biometryFailed, cancelled, keychain(OSStatus)
    case vaultExists, changedElsewhere, writeConflict, keyDerivation(Int32), lockoutUnavailable

    var errorDescription: String? {
        switch self {
        case .keyDerivation(let s): return String(localized: "Vault could not process the password (error \(s)). Nothing was changed.")
        case .lockoutUnavailable: return String(localized: "Vault could not check its count of wrong tries, so it will not try a password right now. Try again in a moment.")
        case .changedElsewhere: return String(localized: "Your vault was changed on this device by another part of Vault. Lock and unlock to continue.")
        case .writeConflict: return String(localized: "Vault could not save because it kept changing at the same moment. Try again.")
        case .vaultExists: return String(localized: "A vault is already saved on this device. Unlock it instead of creating a new one.")
        case .wrongPassword: return String(localized: "That master password is not right.")
        case .wrongRecoveryCode: return String(localized: "That recovery code is not right.")
        case .noVault: return String(localized: "No vault on this device yet.")
        case .corrupt: return String(localized: "The vault could not be read.")
        case .biometryUnavailable: return String(localized: "Face ID or Touch ID is not set up for Vault.")
        case .biometryNotNow:
            #if os(macOS)
            return "Touch ID can't be used right now, for example while the MacBook lid is closed. Unlock with your master password."
            #else
            return "Face ID or Touch ID can't be used right now. Unlock with your master password."
            #endif
        case .biometryFailed: return String(localized: "Touch ID or Face ID could not open the vault. This happens after fingerprints or faces change. Unlock with your master password, then turn it off and on again in Settings.")
        case .cancelled: return "Cancelled."
        case .keychain(let s): return String(localized: "Keychain error \(s).")
        }
    }
}

enum VaultCrypto {
    static let defaultIterations = 650_000

    static func randomBytes(_ n: Int) -> Data {
        var d = Data(count: n)
        let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        precondition(ok == errSecSuccess, "No secure randomness")
        return d
    }

    /// Throws instead of ever returning a key when CommonCrypto reports a failure (a failed call
    /// would otherwise leave an all-zero key that anyone could reproduce).
    static func pbkdf2(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard iterations > 0, iterations <= Int(UInt32.max), !salt.isEmpty else { throw VaultError.keyDerivation(Int32(kCCParamError)) }
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        defer { _ = out.withUnsafeMutableBytes { memset_s($0.baseAddress, 32, 0, 32) } }
        let status = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 pw.map { Int8(bitPattern: $0) }, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                 &out, out.count)
        }
        guard status == kCCSuccess else { throw VaultError.keyDerivation(status) }
        return SymmetricKey(data: out)
    }

    static func recoveryKey(_ code: String, salt: Data) -> SymmetricKey {
        let normalized = code.uppercased().filter { $0.isLetter || $0.isNumber }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalized.utf8)),
                                      salt: salt, info: Data("vault-recovery-v1".utf8), outputByteCount: 32)
    }

    /// Recovery-code symbols: 31 letters and digits, without look-alikes (I, L, O, 0, 1).
    static let recoveryAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    /// 30 symbols from the 31-symbol alphabet, about 148 bits, in six groups of five. Each symbol is
    /// drawn by rejection sampling (random bytes of 248 or more are thrown away), so every symbol is
    /// exactly equally likely; a plain `% 31` would favour the first few.
    static func newRecoveryCode() -> String {
        let n = recoveryAlphabet.count
        let limit = 256 - 256 % n
        var chars: [Character] = []
        while chars.count < 30 {
            for b in randomBytes(32) where Int(b) < limit && chars.count < 30 { chars.append(recoveryAlphabet[Int(b) % n]) }
        }
        return stride(from: 0, to: 30, by: 5).map { String(chars[$0..<$0 + 5]) }.joined(separator: "-")
    }

    static func seal(_ data: Data, key: SymmetricKey, context: String) throws -> Data {
        try AES.GCM.seal(data, using: key, authenticating: Data(context.utf8)).combined!
    }

    static func open(_ data: Data, key: SymmetricKey, context: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(context.utf8))
    }

    // MARK: Envelope

    static func makeEnvelope(vaultKey: SymmetricKey, master: String, recoveryCode: String) throws -> Envelope {
        let salt = randomBytes(16)
        let raw = vaultKey.withUnsafeBytes { Data($0) }
        let pw = try seal(raw, key: pbkdf2(master, salt: salt, iterations: defaultIterations), context: "pw")
        let rc = try seal(raw, key: recoveryKey(recoveryCode, salt: salt), context: "rc")
        return Envelope(salt: salt, iterations: defaultIterations, passwordWrap: pw, recoveryWrap: rc)
    }

    static func unwrap(_ env: Envelope, master: String) throws -> SymmetricKey {
        let derived = try pbkdf2(master, salt: env.salt, iterations: env.iterations)
        do { return SymmetricKey(data: try open(env.passwordWrap, key: derived, context: "pw")) }
        catch { throw VaultError.wrongPassword }
    }

    static func unwrap(_ env: Envelope, recoveryCode: String) throws -> SymmetricKey {
        do { return SymmetricKey(data: try open(env.recoveryWrap, key: recoveryKey(recoveryCode, salt: env.salt), context: "rc")) }
        catch { throw VaultError.wrongRecoveryCode }
    }

    static func unwrap(_ env: RecoveryEnvelope, recoveryCode: String) throws -> SymmetricKey {
        guard env.version == 1, env.salt.count == 16, env.recoveryWrap.count == 60 else { throw VaultError.corrupt }
        do { return SymmetricKey(data: try open(env.recoveryWrap, key: recoveryKey(recoveryCode, salt: env.salt), context: "rc")) }
        catch { throw VaultError.wrongRecoveryCode }
    }

    static func rewrapPassword(_ env: inout Envelope, vaultKey: SymmetricKey, master: String) throws {
        let raw = vaultKey.withUnsafeBytes { Data($0) }
        env.passwordWrap = try seal(raw, key: pbkdf2(master, salt: env.salt, iterations: env.iterations), context: "pw")
    }

    // MARK: Secure Enclave (Face ID / Touch ID)

    static var biometryAvailable: Bool {
        SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    static func biometryName() -> String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return String(localized: "Face ID")
        case .touchID: return String(localized: "Touch ID")
        case .opticID: return String(localized: "Optic ID")
        default: return "Face ID"
        }
    }

    /// Creates a Secure Enclave key that only works after a biometric check with the
    /// currently enrolled faces or fingers, and wraps the vault key to it.
    static func addBiometrics(_ env: inout Envelope, vaultKey: SymmetricKey) throws {
        guard biometryAvailable else { throw VaultError.biometryUnavailable }
        var err: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &err) else {
            throw VaultError.biometryUnavailable
        }
        let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let eph = P256.KeyAgreement.PrivateKey()
        let shared = try eph.sharedSecretFromKeyAgreement(with: se.publicKey)
        let key = bioKey(shared, eph: eph.publicKey.rawRepresentation, se: se.publicKey.rawRepresentation)
        env.bioKey = se.dataRepresentation
        env.bioEphemeral = eph.publicKey.rawRepresentation
        env.bioWrap = try seal(vaultKey.withUnsafeBytes { Data($0) }, key: key, context: "bio")
    }

    static func removeBiometrics(_ env: inout Envelope) {
        env.bioKey = nil; env.bioEphemeral = nil; env.bioWrap = nil
    }

    /// Asks for Face ID / Touch ID (the Secure Enclave enforces it) and returns the vault key.
    static func unwrapWithBiometrics(_ env: Envelope, reason: String) throws -> SymmetricKey {
        guard let handle = env.bioKey, let ephRaw = env.bioEphemeral, let wrap = env.bioWrap, SecureEnclave.isAvailable else {
            throw VaultError.biometryUnavailable
        }
        // Say so plainly when the sensor can't be used (lid closed, no Touch ID keyboard), instead of
        // failing silently. The key itself is untouched.
        guard biometryAvailable else { throw VaultError.biometryNotNow }
        let ctx = LAContext()
        ctx.localizedReason = reason
        ctx.localizedFallbackTitle = ""
        do {
            let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle, authenticationContext: ctx)
            let eph = try P256.KeyAgreement.PublicKey(rawRepresentation: ephRaw)
            let shared = try se.sharedSecretFromKeyAgreement(with: eph)
            let key = bioKey(shared, eph: ephRaw, se: se.publicKey.rawRepresentation)
            return SymmetricKey(data: try open(wrap, key: key, context: "bio"))
        } catch let e as VaultError {
            throw e
        } catch {
            // Only a real cancel stays quiet. Anything else (usually a key invalidated because the
            // enrolled fingers or faces changed) is reported, so the user knows to re-enable it.
            throw isCancel(error) ? VaultError.cancelled : VaultError.biometryFailed
        }
    }

    static func isCancel(_ error: Error) -> Bool {
        let cancelCodes: Set<Int> = [LAError.userCancel.rawValue, LAError.appCancel.rawValue,
                                     LAError.systemCancel.rawValue, LAError.userFallback.rawValue]
        if let ck = error as? CryptoKitError, case .underlyingCoreCryptoError(let code) = ck {
            return Int(code) == Int(errSecUserCanceled) || cancelCodes.contains(Int(code))
        }
        let ns = error as NSError
        if ns.domain == LAErrorDomain { return cancelCodes.contains(ns.code) }
        return ns.code == Int(errSecUserCanceled)
    }

    private static func bioKey(_ shared: SharedSecret, eph: Data, se: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("vault-bio-v1".utf8),
                                       sharedInfo: eph + se, outputByteCount: 32)
    }

    // MARK: Payload

    static func sealPayload(_ p: VaultPayload, key: SymmetricKey) throws -> Data {
        var json = try JSONEncoder.vault.encode(p)
        defer { json.resetBytes(in: 0..<json.count) }
        return try seal(json, key: key, context: "vault-v1")
    }

    static func openPayload(_ d: Data, key: SymmetricKey) throws -> VaultPayload {
        guard var json = try? open(d, key: key, context: "vault-v1") else { throw VaultError.corrupt }
        defer { json.resetBytes(in: 0..<json.count) }
        return try JSONDecoder.vault.decode(VaultPayload.self, from: json)
    }
}

extension JSONEncoder {
    static var vault: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }
}

extension JSONDecoder {
    static var vault: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}

/// Keychain storage for the envelope and the sealed vault. Both live in a Keychain access
/// group shared by the app and its AutoFill extension, readable only while the device is
/// unlocked, and never synced or backed up to another device.
enum VaultKeychain {
    private struct VaultSlot: Codable {
        var index: Int
        var checkpoint: Data?
    }

    static let service = TestMode.isOn ? "com.damediaco.vault.test" + (TestMode.slot.isEmpty ? "" : "." + TestMode.slot) : "com.damediaco.vault"
    static var accessGroup: String? = {
        // Team-prefixed group from the entitlements; nil in unsigned test runs.
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty,
              !prefix.hasPrefix("$(") else { return nil }
        return "\(prefix)com.damediaco.vault.shared"
    }()

    private static func base(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecUseDataProtectionKeychain as String: true]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        return q
    }

    private static func activeSlot() throws -> VaultSlot {
        guard let data = try rawRead("vaultActiveSlot") else { return VaultSlot(index: 0, checkpoint: nil) }
        let slot = try JSONDecoder().decode(VaultSlot.self, from: data)
        guard slot.index == 0 || slot.index == 1 else { throw VaultError.corrupt }
        return slot
    }

    private static func slotted(_ account: String, index: Int) -> String {
        (account == "vault" || account == "envelope") && index == 1 ? account + ".2" : account
    }

    static func read(_ account: String) throws -> Data? {
        let mapped = (account == "vault" || account == "envelope") ? slotted(account, index: try activeSlot().index) : account
        return try rawRead(mapped)
    }

    private static func rawRead(_ account: String) throws -> Data? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess else { throw VaultError.keychain(s) }
        return out as? Data
    }

    static func write(_ account: String, _ data: Data) throws {
        // The sealed vault is written only through `writeVault`, which checks its revision tag.
        precondition(account != "vault", "Write the sealed vault with writeVault(_:expected:newTag:slot:)")
        let mapped = (account == "vault" || account == "envelope") ? slotted(account, index: try activeSlot().index) : account
        try rawWrite(mapped, data)
    }

    private static func rawWrite(_ account: String, _ data: Data, generic: Data? = nil) throws {
        let q = base(account)
        var attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        if let generic { attrs[kSecAttrGeneric as String] = generic }
        var s = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if s == errSecItemNotFound {
            var add = q
            attrs.forEach { add[$0.key] = $0.value }
            s = SecItemAdd(add as CFDictionary, nil)
        }
        guard s == errSecSuccess else { throw VaultError.keychain(s) }
    }

    static func delete(_ account: String) {
        let mapped = (account == "vault" || account == "envelope") ? slotted(account, index: (try? activeSlot().index) ?? 0) : account
        rawDelete(mapped)
    }

    private static func rawDelete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    /// Write both pieces to the inactive slot, then switch one Keychain pointer. A crash leaves
    /// either the complete old vault or the complete new one active, never a mixed pair.
    static func rotateVault(envelope: Data, sealed: Data, checkpoint: Data?, tag: Data) throws {
        let old = try activeSlot()
        let next = 1 - old.index
        try rawWrite(slotted("envelope", index: next), envelope)
        try rawWrite(slotted("vault", index: next), sealed, generic: tag)
        guard try rawRead(slotted("envelope", index: next)) == envelope,
              try rawRead(slotted("vault", index: next)) == sealed else { throw VaultError.corrupt }
        try rawWrite("vaultActiveSlot", JSONEncoder().encode(VaultSlot(index: next, checkpoint: checkpoint)))
        rawDelete(slotted("envelope", index: old.index))
        rawDelete(slotted("vault", index: old.index))
    }

    // MARK: Shared-vault revisions

    /// The sealed vault together with its revision tag. Every process (app, AutoFill, helper) that writes
    /// the vault stamps a new tag on the Keychain item itself, so blob and tag can never disagree.
    struct StoredVault {
        var sealed: Data
        var tag: Data?
        var slot: Int
    }

    static func readVault() throws -> StoredVault? {
        let slot = try activeSlot().index
        var q = base(slotted("vault", index: slot))
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let dict = out as? [String: Any], let data = dict[kSecValueData as String] as? Data
        else { throw VaultError.keychain(s) }
        return StoredVault(sealed: data, tag: dict[kSecAttrGeneric as String] as? Data, slot: slot)
    }

    enum WriteResult { case written, conflict }

    /// Compare-and-swap write of the sealed vault. The Keychain applies the update only if the item still
    /// carries `expected` (the tag this process last read), so a write from another process in between is
    /// detected instead of silently overwritten. `expected == nil` means "no tagged vault yet": it adds the
    /// item, or replaces a vault written by an older version that had no tag.
    static func writeVault(_ sealed: Data, expected: Data?, newTag: Data, slot: Int) throws -> WriteResult {
        guard try activeSlot().index == slot else { return .conflict }
        let account = slotted("vault", index: slot)
        let attrs: [String: Any] = [kSecValueData as String: sealed,
                                    kSecAttrGeneric as String: newTag,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var s: OSStatus
        if let expected {
            var q = base(account)
            q[kSecAttrGeneric as String] = expected
            s = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
            if s == errSecItemNotFound { return .conflict }
        } else {
            switch try readVault() {
            case .some(let current) where current.tag != nil || current.slot != slot: return .conflict
            case .some:
                s = SecItemUpdate(base(account) as CFDictionary, attrs as CFDictionary)
            case .none:
                var add = base(account)
                attrs.forEach { add[$0.key] = $0.value }
                s = SecItemAdd(add as CFDictionary, nil)
                if s == errSecDuplicateItem { return .conflict }
            }
        }
        guard s == errSecSuccess else { throw VaultError.keychain(s) }
        // A rotation (new key) that switched slots meanwhile makes this write stale: report it.
        return try activeSlot().index == slot ? .written : .conflict
    }

    static func activeSlotIndex() throws -> Int { try activeSlot().index }

    static func readCheckpoint() throws -> Data? { try activeSlot().checkpoint }

    static func writeCheckpoint(_ data: Data) throws {
        var slot = try activeSlot()
        slot.checkpoint = data
        try rawWrite("vaultActiveSlot", JSONEncoder().encode(slot))
    }

    enum Presence { case present, missing, unreadable }

    /// Whether a vault is saved here. `.unreadable` means the Keychain refused to answer
    /// (for example while the Mac's screen is locked); that must never be treated as "no vault".
    static func vaultPresence() -> Presence {
        do { return try read("envelope") == nil ? .missing : .present }
        catch { return .unreadable }
    }

    static func eraseVault() {
        for account in ["vault", "vault.2", "envelope", "envelope.2", "vaultActiveSlot"] { rawDelete(account) }
    }
}
