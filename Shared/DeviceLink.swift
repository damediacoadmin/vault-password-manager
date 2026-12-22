import Foundation
import CryptoKit

/// Links a new Mac to the vault by scanning one QR code. Nothing is typed on either device.
///
/// 1. The Mac makes a fresh P-256 key pair and a random channel and shows
///    `vault-mac2:<channel>.<public key>.<name>` as a QR code.
/// 2. The iPhone scans it, makes its own key pair and a random nonce, and posts a hello sealed to the
///    Mac's key (ECDH, HKDF-SHA256, AES-GCM). The hello carries a commitment to the iPhone's nonce, not
///    the nonce itself.
/// 3. The Mac answers with its own random nonce. Only then does the iPhone reveal its nonce, which the
///    Mac checks against the commitment.
/// 4. Both show the same 6-digit match number, a hash of the channel, both public keys and both nonces.
///    Because each side fixed its own contribution before seeing the other's, someone in the middle
///    cannot steer the two numbers to agree (a one-in-a-million guess per attempt).
/// 5. The user taps They Match on the iPhone and approves with Face ID. The iPhone seals the vault ID,
///    vault key and its key envelope (master-password and recovery-code wraps, no Face ID wrap) to the
///    Mac and posts it. The user clicks They Match on the Mac; only then does the Mac fetch and open it,
///    and only from the iPhone key it showed the number for.
/// 6. The Mac downloads the synced vault, unlocks with the same master password as the iPhone, and
///    adds Touch ID straight away.
///
/// Every message goes through the sync server's one-time link channels (written once, read once,
/// gone after 10 minutes). The server only sees ciphertext and public keys.
enum DeviceLink {
    static let prefix = "vault-mac2:"
    /// The same link, started by the Vault Chrome extension popup instead of a Mac.
    static let chromePrefix = "vault-chrome2:"
    /// The earlier typed-code version. Recognised only to say "update Vault on the Mac".
    static let oldPrefix = "vault-mac:"
    /// How long a QR code stays usable on the Mac.
    static let lifetime: TimeInterval = 9 * 60

    enum Kind: Equatable { case mac, chrome }

    struct Request: Equatable {
        let channel: String
        let macKey: Data      // uncompressed P-256 point, 65 bytes (the Mac's or Chrome's)
        let name: String
        var kind: Kind = .mac
    }

    /// The key travels compressed (33 bytes) to keep the code small and easy for a camera to read.
    static func qr(channel: String, macKey: Data, name: String) -> String {
        let key = (try? P256.KeyAgreement.PublicKey(x963Representation: macKey))?.compressedRepresentation ?? macKey
        return "\(prefix)\(channel).\(key.base64URL).\(Data(cleanName(name).utf8).base64URL)"
    }

    static func cleanName(_ name: String) -> String {
        let s = name.filter { !$0.isNewline && !($0.unicodeScalars.first?.properties.generalCategory == .control) }
            .trimmingCharacters(in: .whitespaces)
        return String((s.isEmpty ? "Mac" : s).prefix(40))
    }

    static func parse(_ s: String) -> Request? {
        let lower = s.lowercased()
        let kind: Kind, pre: String
        if lower.hasPrefix(prefix) { kind = .mac; pre = prefix }
        else if lower.hasPrefix(chromePrefix) { kind = .chrome; pre = chromePrefix }
        else { return nil }
        let parts = s.dropFirst(pre.count).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 32, parts[0].allSatisfy(\.isHexDigit),
              let raw = Data(base64URL: parts[1]),
              let point = raw.count == 33 ? try? P256.KeyAgreement.PublicKey(compressedRepresentation: raw)
                        : raw.count == 65 ? try? P256.KeyAgreement.PublicKey(x963Representation: raw) : nil,
              let nameData = Data(base64URL: parts[2]), nameData.count <= 160,
              let name = String(data: nameData, encoding: .utf8), cleanName(name) == name else { return nil }
        return Request(channel: parts[0].lowercased(), macKey: point.x963Representation, name: name, kind: kind)
    }

    // MARK: Crypto

    /// The other one-time channels of one link, derived from the QR's channel.
    static func sub(_ tag: String, _ channel: String) -> String {
        SHA256.hash(data: Data("vault-link-mac-v2/\(tag)/\(channel)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func boxKey(_ shared: SharedSecret, channel: String) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("vault-link-mac-v2".utf8),
                                       sharedInfo: Data(channel.utf8), outputByteCount: 32)
    }

    static func commitment(_ nonce: Data) -> Data {
        Data(SHA256.hash(data: Data("vault-link-mac-v2-commit".utf8) + nonce))
    }

    /// The 6-digit number both screens show, as "123 456".
    static func matchNumber(channel: String, macKey: Data, phoneKey: Data, macNonce: Data, phoneNonce: Data) -> String {
        let t = Data("vault-link-mac-v2-match".utf8) + Data(channel.utf8) + macKey + phoneKey + macNonce + phoneNonce
        let n = SHA256.hash(data: t).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } % 1_000_000
        let s = String(format: "%06llu", n)
        return String(s.prefix(3)) + " " + String(s.suffix(3))
    }

    static func seal<T: Encodable>(_ value: T, key: SymmetricKey, aad: String) throws -> Data {
        var json = try JSONEncoder().encode(value)
        defer { json.resetBytes(in: 0..<json.count) }
        return try AES.GCM.seal(json, using: key, authenticating: Data(aad.utf8)).combined!
    }

    static func open<T: Decodable>(_ type: T.Type, _ box: Data, key: SymmetricKey, aad: String) throws -> T {
        var json = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: Data(aad.utf8))
        defer { json.resetBytes(in: 0..<json.count) }
        return try JSONDecoder().decode(T.self, from: json)
    }

    struct Hello: Codable { var v: Int; var from: String; var commit: Data }
    struct Nonce: Codable { var v: Int; var nonce: Data }
    /// What the Mac gets. The envelope is the iPhone's, without its Face ID wrap.
    struct Package: Codable {
        var v: Int; var id: String; var key: Data; var envelope: Envelope; var from: String
        /// The iPhone's marker of the newest vault version it has seen, so the Mac can refuse an older copy.
        var checkpoint: SyncCheckpoint?
    }

    // MARK: Transport

    @MainActor static func channelURL(_ channel: String) -> URL {
        Sync.server.deletingLastPathComponent().appendingPathComponent("link").appendingPathComponent(channel)
    }

    static func isTransient(_ e: LinkError) -> Bool {
        switch e {
        case .server, .network: return true
        case .http(let c): return c == 429 || c >= 500
        default: return false
        }
    }

    /// Writes one message to a channel. Network hiccups and busy answers are retried; a taken channel is not.
    @MainActor static func put(_ channel: String, pub: Data, box: Data) async throws {
        var req = URLRequest(url: channelURL(channel))
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["pub": pub.base64EncodedString(), "box": box.base64EncodedString()])
        var lastError = LinkError.server
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            let resp: URLResponse
            do { (_, resp) = try await URLSession.shared.data(for: req) } catch {
                lastError = .network(error.localizedDescription); continue
            }
            switch (resp as? HTTPURLResponse)?.statusCode {
            case 200: return
            case 409: throw LinkError.used
            case let c? where c == 429 || c >= 500: lastError = .http(c)
            case let c?: throw LinkError.http(c)
            case nil: lastError = .server
            }
        }
        throw lastError
    }

    /// Reads a channel once (which empties it). Nil while nothing is there.
    @MainActor static func get(_ channel: String) async throws -> (pub: Data, box: Data)? {
        var req = URLRequest(url: channelURL(channel))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let d: Data, resp: URLResponse
        do { (d, resp) = try await URLSession.shared.data(for: req) } catch { throw LinkError.network(error.localizedDescription) }
        switch (resp as? HTTPURLResponse)?.statusCode {
        case 404: return nil
        case 200: break
        case let c?: throw LinkError.http(c)
        case nil: throw LinkError.server
        }
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let pub = o["pub"].flatMap({ Data(base64Encoded: $0) }),
              let box = o["box"].flatMap({ Data(base64Encoded: $0) }) else { throw LinkError.bad }
        return (pub, box)
    }

    enum LinkError: LocalizedError, Equatable {
        case syncOff, locked, server, used, expired, bad, mismatch, noAnswer
        /// The iPhone's vault is not on the sync server yet, so the Mac would get nothing. Carries the sync status.
        case notSynced(String)
        /// The sync server answered with this HTTP status.
        case http(Int)
        case network(String)
        var errorDescription: String? {
            switch self {
            case .syncOff: return String(localized: "Turn on Sync first, so the Mac can download your vault. (L1)")
            case .locked: return String(localized: "Unlock Vault first. (L1)")
            case .noAnswer: return String(localized: "Your Mac or Chrome did not answer. Keep its link window open, start again there, and scan the new code. (L2)")
            case .notSynced(let s): return String(localized: "Your iPhone could not put your vault on the sync server, so the other device would get nothing. Sync says: \(s). Nothing was sent. (L3)")
            case .server: return String(localized: "Could not reach the sync server. Check your connection and try again. (L4)")
            case .http(let c): return String(localized: "The sync server refused the link (status \(c)). Nothing was sent. On your Mac, click Start Again and scan the new code. (L4-\(c))")
            case .network(let m): return String(localized: "No connection to the sync server: \(m) (L4)")
            case .used: return String(localized: "This QR code was already used. Start again on your Mac or in Chrome and scan the new code. (L5)")
            case .expired: return String(localized: "The link expired. Start again for a new code. (L6)")
            case .mismatch: return String(localized: "The numbers did not match, so nothing was linked. Start again on the Mac. (L7)")
            case .bad: return String(localized: "That link did not check out. Start again for a new QR code. (L8)")
            }
        }
    }

    // MARK: iPhone side

    /// One link from the iPhone: handshake, match number, then the sealed vault.
    @MainActor
    final class Sender {
        let request: Request
        private var mine: P256.KeyAgreement.PrivateKey?
        private var key: SymmetricKey?
        private var nonce = VaultCrypto.randomBytes(32)
        private(set) var number: String?
        private var sent = false

        init(request: Request) throws {
            self.request = request
            let p = P256.KeyAgreement.PrivateKey()
            mine = p
            let shared = try p.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: request.macKey))
            key = DeviceLink.boxKey(shared, channel: request.channel)
        }

        func cancel() { mine = nil; key = nil; nonce.resetBytes(in: 0..<nonce.count) }

        /// Says hello, waits for the Mac's nonce, reveals ours, and returns the match number.
        func handshake(deviceName: String, timeout: TimeInterval = 60, pollEvery: UInt64 = 1_000_000_000) async throws -> String {
            guard let mine, let key else { throw LinkError.expired }
            let pub = mine.publicKey.x963Representation
            let hello = Hello(v: 2, from: DeviceLink.cleanName(deviceName), commit: DeviceLink.commitment(nonce))
            try await DeviceLink.put(request.channel, pub: pub, box: DeviceLink.seal(hello, key: key, aad: "lm2-hello"))
            let end = Date().addingTimeInterval(timeout)
            var reply: (pub: Data, box: Data)?
            while reply == nil {
                try Task.checkCancellation()
                do { reply = try await DeviceLink.get(DeviceLink.sub("reply", request.channel)) }
                catch let e as LinkError where DeviceLink.isTransient(e) && Date() < end { reply = nil }
                if reply == nil {
                    guard Date() < end else { throw LinkError.noAnswer }
                    try await Task.sleep(nanoseconds: pollEvery)
                }
            }
            guard let reply, reply.pub == request.macKey,
                  let macNonce = try? DeviceLink.open(Nonce.self, reply.box, key: key, aad: "lm2-reply"),
                  macNonce.v == 2, macNonce.nonce.count == 32 else { cancel(); throw LinkError.bad }
            try await DeviceLink.put(DeviceLink.sub("reveal", request.channel), pub: pub,
                                     box: DeviceLink.seal(Nonce(v: 2, nonce: nonce), key: key, aad: "lm2-reveal"))
            let n = DeviceLink.matchNumber(channel: request.channel, macKey: request.macKey, phoneKey: pub,
                                           macNonce: macNonce.nonce, phoneNonce: nonce)
            number = n
            return n
        }

        /// After They Match and Face ID: seals this vault to the Mac. Once only.
        func send(store: VaultStore, deviceName: String) async throws {
            guard number != nil, !sent, let mine, let key else { throw LinkError.expired }
            guard let k = store.syncKey else { throw LinkError.locked }
            let id = Sync.vaultID(k)
            let package = Package(v: 2, id: id, key: k.withUnsafeBytes { Data($0) },
                                  envelope: try store.portableEnvelope(), from: DeviceLink.cleanName(deviceName),
                                  checkpoint: try? Sync.checkpoint(for: id))
            let box = try DeviceLink.seal(package, key: key, aad: "lm2-vault")
            sent = true
            defer { cancel() }
            try await DeviceLink.put(DeviceLink.sub("vault", request.channel), pub: mine.publicKey.x963Representation, box: box)
        }

        /// Size in bytes of the request body the vault message makes (the server takes at most 4096).
        static func packageBodySize(store: VaultStore) throws -> Int {
            guard let k = store.syncKey else { throw LinkError.locked }
            let id = Sync.vaultID(k)
            let package = Package(v: 2, id: id, key: k.withUnsafeBytes { Data($0) },
                                  envelope: try store.portableEnvelope(), from: String(repeating: "x", count: 40),
                                  checkpoint: try? Sync.checkpoint(for: id))
            let box = try DeviceLink.seal(package, key: SymmetricKey(size: .bits256), aad: "lm2-vault")
            let pub = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
            return try JSONSerialization.data(withJSONObject: ["pub": pub.base64EncodedString(), "box": box.base64EncodedString()]).count
        }
    }

    // MARK: Mac side

    /// What the Mac may use, only after the user clicked They Match.
    struct Accepted {
        let id: String
        let key: SymmetricKey
        let envelope: Envelope
        let from: String
        var checkpoint: SyncCheckpoint? = nil
    }

    /// One linking attempt on the Mac. Everything stays in memory and is dropped on cancel or expiry.
    @MainActor
    final class Requester {
        enum Step { case waiting, compare(number: String, from: String), waitingForPhone, ready(Accepted) }

        let channel: String
        let request: Request
        let started: Date
        private var priv: P256.KeyAgreement.PrivateKey?
        private var key: SymmetricKey?
        private var phoneKey: Data?
        private var phoneCommit: Data?
        private var macNonce = VaultCrypto.randomBytes(32)
        private(set) var senderName: String?
        private(set) var number: String?
        private var matched = false

        var qr: String { DeviceLink.qr(channel: request.channel, macKey: request.macKey, name: request.name) }
        /// True once an iPhone has said hello, so the QR code should no longer be offered.
        var answered: Bool { key != nil }

        init(name: String, now: Date = Date()) {
            let p = P256.KeyAgreement.PrivateKey()
            priv = p
            channel = VaultCrypto.randomBytes(16).map { String(format: "%02x", $0) }.joined()
            request = Request(channel: channel, macKey: p.publicKey.x963Representation, name: DeviceLink.cleanName(name))
            started = now
        }

        func cancel() {
            priv = nil; key = nil; phoneKey = nil; number = nil; matched = false
            macNonce.resetBytes(in: 0..<macNonce.count)
        }

        /// The user clicked They Match. Only now may the vault be fetched.
        func match() { if number != nil { matched = true } }

        /// One step forward, at most a couple of network calls. Network hiccups throw but keep the attempt.
        func poll(now: Date = Date()) async throws -> Step {
            guard let p = priv, now.timeIntervalSince(started) <= lifetime else { cancel(); throw LinkError.expired }
            do {
                if key == nil {
                    guard let m = try await DeviceLink.get(channel) else { return .waiting }
                    // The hello is gone from the server now: whatever happens next, this QR code is spent.
                    do {
                        let shared = try p.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: m.pub))
                        let k = DeviceLink.boxKey(shared, channel: channel)
                        let hello = try DeviceLink.open(Hello.self, m.box, key: k, aad: "lm2-hello")
                        guard hello.v == 2, hello.commit.count == 32 else { throw LinkError.bad }
                        try await DeviceLink.put(DeviceLink.sub("reply", channel), pub: request.macKey,
                                                 box: DeviceLink.seal(Nonce(v: 2, nonce: macNonce), key: k, aad: "lm2-reply"))
                        key = k; phoneKey = m.pub; phoneCommit = hello.commit; senderName = DeviceLink.cleanName(hello.from)
                    } catch { cancel(); throw (error as? LinkError) ?? LinkError.bad }
                    return .waiting
                }
                guard let k = key, let phoneKey, let senderName else { throw LinkError.bad }
                if number == nil {
                    guard let m = try await DeviceLink.get(DeviceLink.sub("reveal", channel)) else { return .waiting }
                    do {
                        let reveal = try DeviceLink.open(Nonce.self, m.box, key: k, aad: "lm2-reveal")
                        guard m.pub == phoneKey, reveal.v == 2, reveal.nonce.count == 32,
                              DeviceLink.commitment(reveal.nonce) == phoneCommit else { throw LinkError.bad }
                        number = DeviceLink.matchNumber(channel: channel, macKey: request.macKey, phoneKey: phoneKey,
                                                        macNonce: macNonce, phoneNonce: reveal.nonce)
                    } catch { cancel(); throw LinkError.bad }
                }
                guard let number else { throw LinkError.bad }
                guard matched else { return .compare(number: number, from: senderName) }
                guard let m = try await DeviceLink.get(DeviceLink.sub("vault", channel)) else { return .waitingForPhone }
                do {
                    guard m.pub == phoneKey else { throw LinkError.bad }
                    var package = try DeviceLink.open(Package.self, m.box, key: k, aad: "lm2-vault")
                    defer { package.key.resetBytes(in: 0..<package.key.count) }
                    let e = package.envelope
                    guard package.v == 2, package.key.count == 32, e.version == 1, e.salt.count == 16,
                          (100_000...5_000_000).contains(e.iterations), e.passwordWrap.count == 60, e.recoveryWrap.count == 60,
                          e.bioKey == nil, e.bioWrap == nil, e.bioEphemeral == nil else { throw LinkError.bad }
                    let vaultKey = SymmetricKey(data: package.key)
                    guard Sync.vaultID(vaultKey) == package.id,
                          package.checkpoint.map({ $0.id == package.id && $0.version >= 0 && $0.digest.count == 32 }) ?? true
                    else { throw LinkError.bad }
                    cancel()
                    return .ready(Accepted(id: package.id, key: vaultKey, envelope: e, from: senderName, checkpoint: package.checkpoint))
                } catch { cancel(); throw LinkError.bad }
            } catch let e as LinkError {
                if !DeviceLink.isTransient(e) { cancel() }
                throw e
            }
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
