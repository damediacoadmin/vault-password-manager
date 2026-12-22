import Foundation
import CryptoKit
import LocalAuthentication
import UniformTypeIdentifiers
import SwiftUI

/// An encrypted backup file (.vaultbackup): versioned JSON holding the vault's key envelope (master
/// password and recovery-code wraps, never this device's Face ID / Touch ID wrap) and the sealed payload.
/// It opens only with that vault's master password or recovery code. Nothing in it is readable without one.
struct VaultBackup: Codable {
    static let format = "vault-backup"
    static let fileExtension = "vaultbackup"

    var format = VaultBackup.format
    var version = 1
    var created: Date
    var itemCount: Int
    var envelope: Envelope
    var sealed: Data
    /// Sealed file chunks by id, each sealed with its own key from inside `sealed`. Optional: backups
    /// made before files existed have none, and older versions of Vault ignore it.
    var files: [String: Data]? = nil

    enum BackupError: LocalizedError {
        case notABackup, newerVersion, wrongSecret
        var errorDescription: String? {
            switch self {
            case .notABackup: return String(localized: "That file is not a Vault backup.")
            case .newerVersion: return String(localized: "That backup was made by a newer version of Vault. Update Vault, then try again.")
            case .wrongSecret: return String(localized: "That master password or recovery code does not open this backup.")
            }
        }
    }

    /// What a backup holds once opened.
    struct Opened {
        var envelope: Envelope
        var key: SymmetricKey
        var payload: VaultPayload
        var usedRecoveryCode: Bool
    }

    func encoded() throws -> Data {
        let e = JSONEncoder.vault
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    static func decode(_ data: Data) throws -> VaultBackup {
        guard let b = try? JSONDecoder.vault.decode(VaultBackup.self, from: data), b.format == format else { throw BackupError.notABackup }
        guard b.version == 1 else { throw BackupError.newerVersion }
        return b
    }

    /// Opens with the recovery code (fast) or else the master password (slow, run off the main thread).
    func open(secret: String) async throws -> Opened {
        let env = envelope
        let sealed = self.sealed
        return try await Task.detached(priority: .userInitiated) { () throws -> Opened in
            if let k = try? VaultCrypto.unwrap(env, recoveryCode: secret) {
                return Opened(envelope: env, key: k, payload: try VaultCrypto.openPayload(sealed, key: k), usedRecoveryCode: true)
            }
            do {
                let k = try VaultCrypto.unwrap(env, master: secret)
                return Opened(envelope: env, key: k, payload: try VaultCrypto.openPayload(sealed, key: k), usedRecoveryCode: false)
            } catch VaultError.wrongPassword { throw BackupError.wrongSecret }
        }.value
    }

    static var contentType: UTType { UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json }

    static func filename(_ base: String, ext: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "\(base) \(f.string(from: date)).\(ext)"
    }
}

extension VaultStore {
    /// An encrypted backup of the vault as it is now.
    func makeBackup() throws -> Data {
        guard state == .unlocked, let k = syncKey else { throw VaultError.noVault }
        let files = try sealedFilesForBackup()
        return try VaultBackup(created: Date(), itemCount: payload.items.count, envelope: portableEnvelope(),
                               sealed: VaultCrypto.sealPayload(payload, key: k), files: files.isEmpty ? nil : files).encoded()
    }

    /// Restores a backup. With no vault on this device the backup becomes the vault (opened with the
    /// recovery code, a new master password is then required). With an open vault the backup is merged
    /// in with the sync rules, so nothing is duplicated or replaced. Returns how many items it held.
    @discardableResult
    func restoreBackup(_ data: Data, secret: String, useBiometrics: Bool = false) async throws -> Int {
        let backup = try VaultBackup.decode(data)
        let opened = try await backup.open(secret: secret)
        switch state {
        case .empty:
            guard VaultKeychain.vaultPresence() == .missing else { reloadState(); throw VaultError.vaultExists }
            try adopt(envelope: opened.envelope, key: opened.key, payload: opened.payload, useBiometrics: useBiometrics)
            if opened.usedRecoveryCode { requireNewMaster() }
            adoptBackupFiles(backup.files)
        case .unlocked:
            mergeIn(opened.payload)
            adoptBackupFiles(backup.files)
        case .locked:
            throw VaultError.noVault
        }
        return opened.payload.items.count
    }
}

/// Unencrypted exports. Only ever produced on request, after re-authentication, into a file the user picks.
enum PlainExport {
    /// Logins as CSV with the columns most password managers and browsers import
    /// (name, url, username, password, note), plus totp. Extra websites go in the note.
    static func csv(_ payload: VaultPayload) -> Data {
        var lines = ["name,url,username,password,note,totp"]
        for it in payload.items where it.kind == .login && it.trashed == nil {
            let sites = it.websiteURLs
            var note = it.notes
            if sites.count > 1 { note += (note.isEmpty ? "" : "\n") + "Other websites: " + sites.dropFirst().joined(separator: ", ") }
            lines.append([it.title, sites.first ?? "", it.username, it.password, note, it.otp].map(field).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Everything, including cards, notes, one-time code secrets and passkeys, as readable JSON.
    static func json(_ payload: VaultPayload) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        var p = payload
        p.aiLog = []   // the Claude access log is not vault data
        return try e.encode(p)
    }

    private static func field(_ s: String) -> String {
        // Quote every field; a leading = + - @ is prefixed with ' so spreadsheets don't run it as a formula.
        var v = s
        if let c = v.first, "=+-@\t\r".contains(c) { v = "'" + v }
        return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Asks for Face ID / Touch ID (or the device passcode) before an unencrypted export.
enum ExportAuth {
    static func confirm(reason: String) async -> Bool {
        let ctx = LAContext()
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// A file handed to the system save sheet. Its bytes are written only where the user chooses.
struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, VaultBackup.contentType] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
