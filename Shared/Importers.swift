import Foundation

/// Exports from other password managers. Each is recognised by its header row (or JSON shape), so the
/// file name does not matter. Everything is read in memory; nothing is written to disk.
extension DashlaneImport {
    enum Source: String {
        case dashlane = "Dashlane", onePassword = "1Password", bitwarden = "Bitwarden", lastPass = "LastPass"
        case chrome = "Chrome", apple = "Apple Passwords", authenticator = "Google Authenticator"
    }

    /// Works out which app made a CSV from its (lowercased, trimmed) header.
    static func source(header: [String]) -> Source {
        let h = Set(header)
        if h.contains("login_uri") || h.contains("login_username") { return .bitwarden }
        if h.contains("grouping") && h.contains("extra") { return .lastPass }
        if h.contains("otpauth") && h.contains("title") {
            return h.contains("archived") || h.contains("tags") || h.contains("favorite") ? .onePassword : .apple
        }
        if Array(header.prefix(4)) == ["name", "url", "username", "password"] { return .chrome }
        return .dashlane
    }

    /// One CSV row from a non-Dashlane app. Nil for a row with nothing worth keeping.
    static func foreignItem(_ src: Source, _ rec: [String: String]) -> VaultItem? {
        func v(_ k: String) -> String { (rec[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var norm: [String: String] = [:]
        var fields: [VaultItem.Field] = []
        var favorite = false
        var urls: [String] = []
        var isNote = false
        switch src {
        case .onePassword:
            norm = ["title": v("title"), "username": v("username"), "password": v("password"), "otp": v("otpauth"), "note": v("notes"),
                    "category": v("tags").split(separator: ",").first.map(String.init) ?? ""]
            urls = [v("url")]
            favorite = v("favorite").lowercased() == "true"
        case .bitwarden:
            norm = ["title": v("name"), "username": v("login_username"), "password": v("login_password"), "otp": v("login_totp"),
                    "note": v("notes"), "category": v("folder")]
            urls = v("login_uri").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            favorite = v("favorite") == "1"
            isNote = v("type") == "note"
            for line in v("fields").split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { fields.append(.init(label: parts[0], value: parts[1])) }
            }
        case .lastPass:
            norm = ["title": v("name"), "username": v("username"), "password": v("password"), "otp": v("totp"),
                    "note": v("extra"), "category": v("grouping")]
            urls = [v("url")]
            favorite = v("fav") == "1"
            isNote = v("url") == "http://sn"
            if isNote { urls = [] }
        case .chrome:
            norm = ["title": v("name"), "username": v("username"), "password": v("password"), "note": v("note")]
            urls = [v("url")]
        case .apple:
            norm = ["title": v("title"), "username": v("username"), "password": v("password"), "otp": v("otpauth"), "note": v("notes")]
            urls = [v("url")]
        case .dashlane, .authenticator:
            return nil
        }
        urls = urls.filter { !$0.isEmpty }
        if isNote || (norm["password"]?.isEmpty != false && norm["username"]?.isEmpty != false && urls.isEmpty) {
            guard norm["note"]?.isEmpty == false || norm["title"]?.isEmpty == false else { return nil }
            var it = VaultItem(kind: .note, title: norm["title"].flatMap { $0.isEmpty ? nil : $0 } ?? "Note", notes: norm["note"] ?? "")
            it.collection = norm["category"] ?? ""
            it.fields = fields
            it.favorite = favorite
            return it
        }
        var rec = norm
        rec["url"] = urls.first ?? ""
        guard var it = makeItem(kind: .login, rec) else { return nil }
        it.urls = urls
        if it.title.isEmpty || it.title == it.username { it.title = it.primaryHost.map(Domain.base) ?? it.title }
        it.fields += fields
        it.favorite = favorite
        return it
    }

    // MARK: Bitwarden JSON

    static func isBitwardenJSON(_ top: [String: Any]) -> Bool {
        guard let items = top["items"] as? [[String: Any]] else { return false }
        return top["encrypted"] != nil || items.first?["type"] is NSNumber
    }

    static func parseBitwarden(_ top: [String: Any], into r: inout Result) throws {
        if top["encrypted"] as? Bool == true { throw ImportError.encrypted }
        let folders = Dictionary(((top["folders"] as? [[String: Any]]) ?? []).compactMap { f -> (String, String)? in
            guard let id = f["id"] as? String, let name = f["name"] as? String else { return nil }
            return (id, name)
        }, uniquingKeysWith: { a, _ in a })
        func s(_ d: [String: Any]?, _ k: String) -> String {
            if let x = d?[k] as? String { return x.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = d?[k] as? NSNumber { return n.stringValue }
            return ""
        }
        for e in (top["items"] as? [[String: Any]]) ?? [] {
            var it = VaultItem()
            it.title = s(e, "name")
            it.notes = s(e, "notes")
            it.favorite = e["favorite"] as? Bool ?? false
            if let fid = e["folderId"] as? String { it.collection = folders[fid] ?? "" }
            for f in (e["fields"] as? [[String: Any]]) ?? [] {
                let label = s(f, "name"), value = s(f, "value")
                if !label.isEmpty || !value.isEmpty {
                    it.fields.append(.init(label: label.isEmpty ? "Field" : label, value: value, secret: (f["type"] as? NSNumber)?.intValue == 1))
                }
            }
            switch (e["type"] as? NSNumber)?.intValue ?? 0 {
            case 1:
                let l = e["login"] as? [String: Any]
                it.kind = .login
                it.username = s(l, "username")
                it.password = s(l, "password")
                it.otp = s(l, "totp")
                it.urls = ((l?["uris"] as? [[String: Any]]) ?? []).map { s($0, "uri") }.filter { !$0.isEmpty }
                if it.title.isEmpty { it.title = it.primaryHost.map(Domain.base) ?? it.username }
                guard !it.password.isEmpty || !it.username.isEmpty else { r.skipped += 1; continue }
            case 2:
                it.kind = .note
                if it.title.isEmpty { it.title = "Note" }
            case 3:
                let c = e["card"] as? [String: Any]
                it.kind = .card
                let parts: [(String, String, Bool)] = [("Name on card", "cardholderName", false), ("Brand", "brand", false), ("Number", "number", true),
                                                       ("Expiry month", "expMonth", false), ("Expiry year", "expYear", false), ("Security code", "code", true)]
                it.fields.insert(contentsOf: parts.compactMap { p in let x = s(c, p.1); return x.isEmpty ? nil : .init(label: p.0, value: x, secret: p.2) }, at: 0)
            case 4:
                let d = e["identity"] as? [String: Any] ?? [:]
                it.kind = .identity
                it.fields.insert(contentsOf: d.keys.sorted().compactMap { k in
                    let x = s(d, k)
                    return x.isEmpty ? nil : .init(label: readable(k), value: x, secret: ["ssn", "passportNumber", "licenseNumber"].contains(k))
                }, at: 0)
            default:
                r.skipped += 1; continue
            }
            guard it.hasContent else { r.skipped += 1; continue }
            r.items.append(it)
        }
    }

    /// "passportNumber" becomes "Passport number".
    private static func readable(_ key: String) -> String {
        var out = ""
        for ch in key { if ch.isUppercase { out += " " + ch.lowercased() } else { out.append(ch) } }
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    // MARK: Google Authenticator export

    /// A text file or scanned QR code holding one or more otpauth-migration:// links.
    static func parseMigration(_ text: String, into r: inout Result) throws {
        let links = text.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.lowercased().hasPrefix("otpauth-migration://") }
        guard !links.isEmpty else { return }
        for link in links {
            for acct in try OTPMigration.parse(link) {
                guard let url = acct.otpauthURL else { r.skipped += 1; continue }
                var it = VaultItem(kind: .login, title: acct.issuer.isEmpty ? acct.name : acct.issuer, username: acct.name)
                it.otp = url
                r.items.append(it)
            }
        }
    }
}

// MARK: - Merge plan

/// What an import will do to the vault, worked out before anything is saved so the review screen can
/// show it. Passwords already in Vault are never overwritten: a login whose password differs comes in
/// as its own item, so nothing is lost if the export is older than the vault.
struct ImportPlan: Equatable {
    var new: [VaultItem] = []
    /// Existing items with only the missing pieces filled in (one-time code, websites, notes).
    var updated: [VaultItem] = []
    /// Exact duplicates of something already in Vault (or earlier in the same file).
    var skipped = 0
    /// Logins that match one in Vault by site and user name but have a different password.
    var differentPassword = 0

    var total: Int { new.count + updated.count }

    static func make(_ incoming: [VaultItem], existing: [VaultItem]) -> ImportPlan {
        var plan = ImportPlan()
        var pool = existing                      // existing items, updated as we go
        var changed = Set<UUID>()
        func key(_ it: VaultItem) -> String {
            let site = it.primaryHost.map { Domain.base($0) } ?? it.title.lowercased()
            return site.lowercased() + "\u{1}" + it.username.lowercased()
        }
        func sameContent(_ a: VaultItem, _ b: VaultItem) -> Bool {
            a.kind == b.kind && a.title == b.title && a.notes == b.notes
                && a.fields.map { [$0.label, $0.value] } == b.fields.map { [$0.label, $0.value] }
        }
        for item in incoming {
            if item.kind == .login {
                let k = key(item)
                let matches = (pool + plan.new).filter { $0.kind == .login && key($0) == k }
                if let same = matches.first(where: { $0.password == item.password || item.password.isEmpty }) {
                    // Same site, user name and password: fill in only what the vault copy lacks.
                    guard let i = pool.firstIndex(where: { $0.id == same.id }) else { plan.skipped += 1; continue }
                    var e = pool[i], touched = false
                    if e.otp.isEmpty, !item.otp.isEmpty { e.otp = item.otp; touched = true }
                    let have = Set(e.urls.compactMap(Domain.host(from:)))
                    let extra = item.urls.filter { u in Domain.host(from: u).map { !have.contains($0) } ?? false }
                    if !extra.isEmpty { e.urls += extra; touched = true }
                    if e.notes.isEmpty, !item.notes.isEmpty { e.notes = item.notes; touched = true }
                    if touched { e.modified = Date(); pool[i] = e; changed.insert(e.id) } else { plan.skipped += 1 }
                    continue
                }
                if !matches.isEmpty { plan.differentPassword += 1 }
                plan.new.append(item)
            } else if (pool + plan.new).contains(where: { sameContent($0, item) }) {
                plan.skipped += 1
            } else {
                plan.new.append(item)
            }
        }
        plan.updated = pool.filter { changed.contains($0.id) }
        return plan
    }
}

// MARK: - otpauth-migration (Google Authenticator "Transfer accounts")

/// Reads the otpauth-migration://offline?data=... links Google Authenticator puts in its export QR
/// codes. The data is a small protobuf message; this reads just the fields Vault needs.
enum OTPMigration {
    struct Account: Equatable {
        var secret: Data
        var name: String
        var issuer: String
        var algorithm: Int      // 0 unspecified, 1 SHA1, 2 SHA256, 3 SHA512, 4 MD5
        var digits: Int         // 0 unspecified, 1 six, 2 eight
        var type: Int           // 0 unspecified, 1 HOTP, 2 TOTP
        var counter: UInt64

        /// The standard otpauth:// link, or nil for kinds Vault cannot show codes for
        /// (counter-based HOTP, or MD5).
        var otpauthURL: String? {
            guard type != 1, algorithm != 4, !secret.isEmpty else { return nil }
            var c = URLComponents()
            c.scheme = "otpauth"; c.host = "totp"
            c.path = "/" + (issuer.isEmpty ? name : "\(issuer):\(name)")
            var q = [URLQueryItem(name: "secret", value: Base32.encode(secret))]
            if !issuer.isEmpty { q.append(.init(name: "issuer", value: issuer)) }
            q.append(.init(name: "algorithm", value: algorithm == 2 ? "SHA256" : algorithm == 3 ? "SHA512" : "SHA1"))
            q.append(.init(name: "digits", value: digits == 2 ? "8" : "6"))
            c.queryItems = q
            return c.string
        }
    }

    enum Failure: LocalizedError {
        case notMigrationLink, badData
        var errorDescription: String? {
            switch self {
            case .notMigrationLink: return String(localized: "This is not a Google Authenticator export.")
            case .badData: return String(localized: "This Google Authenticator export could not be read.")
            }
        }
    }

    static func parse(_ link: String) throws -> [Account] {
        guard link.lowercased().hasPrefix("otpauth-migration://"), let comps = URLComponents(string: link),
              let raw = comps.queryItems?.first(where: { $0.name == "data" })?.value else { throw Failure.notMigrationLink }
        var b64 = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: " ", with: "+")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { throw Failure.badData }
        return try payload(data)
    }

    /// MigrationPayload: field 1 is a repeated OtpParameters message; the rest (version, batch) is skipped.
    static func payload(_ data: Data) throws -> [Account] {
        var r = ProtoReader(data)
        var out: [Account] = []
        while let (field, wire) = try r.tag() {
            if field == 1, wire == 2 { out.append(try account(r.bytes())) } else { try r.skip(wire) }
        }
        return out
    }

    private static func account(_ data: Data) throws -> Account {
        var r = ProtoReader(data)
        var a = Account(secret: Data(), name: "", issuer: "", algorithm: 0, digits: 0, type: 0, counter: 0)
        while let (field, wire) = try r.tag() {
            switch (field, wire) {
            case (1, 2): a.secret = try r.bytes()
            case (2, 2): a.name = String(decoding: try r.bytes(), as: UTF8.self)
            case (3, 2): a.issuer = String(decoding: try r.bytes(), as: UTF8.self)
            case (4, 0): a.algorithm = Int(clamping: try r.varint())
            case (5, 0): a.digits = Int(clamping: try r.varint())
            case (6, 0): a.type = Int(clamping: try r.varint())
            case (7, 0): a.counter = try r.varint()
            default: try r.skip(wire)
            }
        }
        // Google puts "Issuer:name" in the name when both are set; keep the plain name.
        if !a.issuer.isEmpty, a.name.hasPrefix(a.issuer + ":") { a.name = String(a.name.dropFirst(a.issuer.count + 1)) }
        return a
    }
}

/// Just enough protobuf wire format to read the messages above. Bounds-checked: bad input throws.
struct ProtoReader {
    private let b: [UInt8]
    private var p = 0
    init(_ d: Data) { b = [UInt8](d) }

    mutating func varint() throws -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard p < b.count, shift < 64 else { throw OTPMigration.Failure.badData }
            let x = b[p]; p += 1
            v |= UInt64(x & 0x7f) << shift
            if x & 0x80 == 0 { return v }
            shift += 7
        }
    }

    /// The next field number and wire type, or nil at the end.
    mutating func tag() throws -> (Int, Int)? {
        guard p < b.count else { return nil }
        let t = try varint()
        guard t >> 3 > 0, t >> 3 < 1 << 29 else { throw OTPMigration.Failure.badData }
        return (Int(t >> 3), Int(t & 7))
    }

    mutating func bytes() throws -> Data {
        let n = try varint()
        guard n <= UInt64(b.count - p) else { throw OTPMigration.Failure.badData }
        defer { p += Int(n) }
        return Data(b[p..<(p + Int(n))])
    }

    mutating func skip(_ wire: Int) throws {
        switch wire {
        case 0: _ = try varint()
        case 1: guard b.count - p >= 8 else { throw OTPMigration.Failure.badData }; p += 8
        case 2: _ = try bytes()
        case 5: guard b.count - p >= 4 else { throw OTPMigration.Failure.badData }; p += 4
        default: throw OTPMigration.Failure.badData
        }
    }
}

enum Base32 {
    static func encode(_ d: Data) -> String {
        let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = "", buffer = 0, bits = 0
        for byte in d {
            buffer = (buffer << 8) | Int(byte); bits += 8
            while bits >= 5 { out.append(a[(buffer >> (bits - 5)) & 31]); bits -= 5 }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { out.append(a[(buffer << (5 - bits)) & 31]) }
        return out
    }
}
