import Foundation
import CryptoKit

/// Links the Vault Chrome extension to this vault by QR code.
///
/// Chrome shows `vault-link:<channel>.<public key>`. This device scans it, and after Face ID seals
/// the vault ID, vault key, and local master-password envelope to that public key (ECDH P-256,
/// HKDF-SHA256, AES-GCM) and drops the
/// sealed box on the sync server's one-time hand-off channel. Only the waiting browser holds the
/// matching private key, so the server never sees what is inside. Chrome then downloads the
/// already-encrypted vault from sync and opens it itself.
enum ChromeLink {
    struct Request: Equatable {
        let channel: String
        let browserKey: Data      // uncompressed P-256 point, 65 bytes
    }

    static let prefix = "vault-link:"

    static func parse(_ s: String) -> Request? {
        guard s.lowercased().hasPrefix(prefix) else { return nil }
        let rest = s.dropFirst(prefix.count).split(separator: ".", maxSplits: 1).map(String.init)
        guard rest.count == 2, rest[0].count == 32, rest[0].allSatisfy(\.isHexDigit),
              let key = Data(base64URL: rest[1]), key.count == 65,
              (try? P256.KeyAgreement.PublicKey(x963Representation: key)) != nil else { return nil }
        return Request(channel: rest[0].lowercased(), browserKey: key)
    }

    enum LinkError: LocalizedError {
        case syncOff, locked, server, browserCode
        var errorDescription: String? {
            switch self {
            case .syncOff: return String(localized: "Turn on Sync first, so Chrome can download your vault.")
            case .locked: return String(localized: "Unlock Vault first.")
            case .server: return String(localized: "Could not reach the sync server. Check your connection and try again.")
            case .browserCode: return String(localized: "That code does not match the Vault Chrome popup. Scan its QR code again.")
            }
        }
    }

    /// Code shown only by the sending device. Chrome requires the user to type it
    /// before accepting a hand-off, so reading the public QR is not enough to link.
    static func confirmationCode(channel: String, browserKey: Data, senderKey: Data) -> String {
        let transcript = Data("vault-link-confirm-v1".utf8) + Data(channel.utf8) + browserKey + senderKey
        let digest = SHA256.hash(data: transcript)
        let number = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 100_000_000
        return String(format: "%08u", number)
    }

    /// The browser shows this 64-bit check code next to its QR. The phone requires it
    /// before sending key material, so a different QR cannot be accepted silently.
    static func browserCode(_ r: Request) -> String {
        let transcript = Data("vault-link-browser-check-v1".utf8) + Data(r.channel.utf8) + r.browserKey
        let digest = SHA256.hash(data: transcript)
        let hex = digest.prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { i in
            String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 4)])
        }.joined(separator: "-")
    }

    @MainActor
    static func send(_ r: Request, browserCode: String, store: VaultStore, deviceName: String) async throws -> String {
        guard browserCode.uppercased().filter(\.isHexDigit) == Self.browserCode(r).filter(\.isHexDigit) else { throw LinkError.browserCode }
        guard TestMode.isOn || (Sync.configured && UserDefaults.standard.bool(forKey: "syncEnabled")) else { throw LinkError.syncOff }
        guard let k = store.syncKey else { throw LinkError.locked }
        let envelope = try JSONEncoder.vault.encode(store.portableEnvelope()).base64EncodedString()
        let body: [String: Any] = ["v": 1, "id": Sync.vaultID(k), "key": k.withUnsafeBytes { Data($0) }.base64EncodedString(), "envelope": envelope, "from": deviceName]
        var json = try JSONSerialization.data(withJSONObject: body)
        defer { json.resetBytes(in: 0..<json.count) }
        let browser = try P256.KeyAgreement.PublicKey(x963Representation: r.browserKey)
        let mine = P256.KeyAgreement.PrivateKey()
        let shared = try mine.sharedSecretFromKeyAgreement(with: browser)
        let sym = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("vault-link-v1".utf8),
                                                 sharedInfo: Data(r.channel.utf8), outputByteCount: 32)
        let box = try AES.GCM.seal(json, using: sym, authenticating: Data("link".utf8)).combined!
        var req = URLRequest(url: Sync.server.deletingLastPathComponent().appendingPathComponent("link").appendingPathComponent(r.channel))
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["pub": mine.publicKey.x963Representation.base64EncodedString(),
                                                                   "box": box.base64EncodedString()])
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw LinkError.server }
        return confirmationCode(channel: r.channel, browserKey: r.browserKey, senderKey: mine.publicKey.x963Representation)
    }
}

extension Data {
    init?(base64URL s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}
