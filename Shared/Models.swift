import Foundation

enum ItemKind: String, Codable, CaseIterable, Identifiable {
    case login, card, bank, identity, note, personal
    var id: String { rawValue }

    var label: String {
        switch self {
        case .login: return String(localized: "Logins")
        case .card: return String(localized: "Cards")
        case .bank: return String(localized: "Bank accounts")
        case .identity: return String(localized: "IDs")
        case .note: return String(localized: "Notes")
        case .personal: return String(localized: "Personal info")
        }
    }

    var singular: String {
        switch self {
        case .login: return String(localized: "Login")
        case .card: return String(localized: "Card")
        case .bank: return String(localized: "Bank account")
        case .identity: return String(localized: "ID")
        case .note: return String(localized: "Secure note")
        case .personal: return String(localized: "Personal info")
        }
    }

    var symbol: String {
        switch self {
        case .login: return "key"
        case .card: return "creditcard"
        case .bank: return "building.columns"
        case .identity: return "person.text.rectangle"
        case .note: return "note.text"
        case .personal: return "person.crop.circle"
        }
    }

    /// Only logins can ever be handed to an AI assistant.
    var aiEligible: Bool { self == .login }
}

struct PasswordChange: Codable, Hashable {
    var password: String
    var changed: Date
}

struct VaultItem: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var kind: ItemKind = .login
    var title: String = ""
    var username: String = ""
    var password: String = ""
    var urls: [String] = []
    var otp: String = ""            // otpauth:// URL or bare base32 secret
    var notes: String = ""
    var fields: [Field] = []        // extra labelled values (card number, ID number...)
    var collection: String = ""
    var favorite: Bool = false
    var aiAllowed: Bool = true      // only honoured for logins
    var created: Date = Date()
    var modified: Date = Date()
    var passwordChanged: Date = Date()
    var lastUsed: Date?
    var history: [PasswordChange] = []
    var passkeys: [Passkey]? = nil
    /// When it was moved to the Trash. Trashed items are hidden everywhere except the Trash and are
    /// deleted for good after `VaultItem.trashDays`. Optional, so vaults saved before the Trash still open.
    var trashed: Date? = nil
    /// Sealed photos and files (see Attachments.swift). Optional, so older vaults still open.
    var attachments: [Attachment]? = nil
    var tags: [String]? = nil       // any number of labels, alongside the one collection

    static let trashDays: Double = 30

    /// A labelled value: the built-in card and ID fields, and custom fields you name yourself on any
    /// item. A secret one stays hidden until revealed and is copied with the expiring clipboard.
    struct Field: Codable, Hashable, Identifiable {
        var id: UUID = UUID()
        var label: String
        var value: String
        var secret: Bool = false

        init(id: UUID = UUID(), label: String, value: String, secret: Bool = false) {
            self.id = id; self.label = label; self.value = value; self.secret = secret
        }

        /// The label in the reader's language. Built-in labels ("Number", "Expires") are stored in
        /// English so matching and sync stay the same on every device; only the display changes.
        var displayLabel: String {
            label.isEmpty ? String(localized: "Field") : Bundle.main.localizedString(forKey: label, value: label, table: nil)
        }

        /// Older or hand-made payloads may leave out the id or the secret flag.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
            value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
            secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        }
    }

    /// Old passwords kept per item.
    static let historyLimit = 20

    var primaryHost: String? { urls.compactMap(Domain.host(from:)).first }

    /// The collection and every tag, trimmed, without repeats (case ignored), in the order given.
    var labels: [String] {
        var seen = Set<String>(), out: [String] = []
        for l in [collection] + (tags ?? []) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, seen.insert(t.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    /// Tags typed as one line, split on commas: "work, travel" becomes ["work", "travel"].
    static func tags(from line: String) -> [String]? {
        var seen = Set<String>()
        let list = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return list.isEmpty ? nil : Array(list.prefix(20).map { String($0.prefix(40)) })
    }

    /// Friendly name for lists: "google.com" or "accounts.google.com" titles become "Google".
    var displayName: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        let looksLikeHost = !t.isEmpty && !t.contains(" ") && t.contains(".")
        if !t.isEmpty && !looksLikeHost { return t }
        let host = Domain.host(from: t) ?? primaryHost
        guard let h = host else { return t.isEmpty ? (username.isEmpty ? "Untitled" : username) : t }
        if h.allSatisfy({ $0.isNumber || $0 == "." }) { return h }          // IP address
        let first = Domain.base(h).split(separator: ".").first.map(String.init) ?? h
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    /// The part before the main domain, when it helps tell logins apart: "accounts" for accounts.google.com.
    var hostHint: String? {
        guard kind == .login, let h = primaryHost else { return nil }
        let base = Domain.base(h)
        guard h != base, h.hasSuffix(base) else { return nil }
        let sub = String(h.dropLast(base.count + 1))
        return sub.isEmpty || sub == "www" || sub == "login" ? nil : sub
    }

    var subtitle: String {
        switch kind {
        case .login: return username.isEmpty ? (primaryHost ?? "") : username
        case .card:
            if let n = fields.first(where: { $0.label == "Number" })?.value, n.count >= 4 { return "Ending in \(n.suffix(4))" }
            return ""
        case .bank:
            if let n = fields.first(where: { $0.label == "Account number" })?.value, n.count >= 4 { return "Ending in \(n.suffix(4))" }
            return ""
        case .identity, .personal: return fields.first?.label ?? ""
        case .note: return notes.split(separator: "\n").first.map(String.init) ?? ""
        }
    }

    mutating func setPassword(_ new: String) {
        guard new != password else { return }
        if !password.isEmpty { history.insert(PasswordChange(password: password, changed: passwordChanged), at: 0) }
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        password = new
        passwordChanged = Date()
        modified = Date()
    }

    /// Websites, in order (the first is the primary one shown and edited first).
    var websiteURLs: [String] { urls.filter { !$0.hasPrefix("app:") } }
    /// App links ("app:<App ID>") saved by AutoFill for app sign-ins. Edited separately, never dropped by a website edit.
    var appURLs: [String] { urls.filter { $0.hasPrefix("app:") } }

    /// The full URL list after an edit: websites first, then app links, trimmed, without blanks or repeats.
    static func combinedURLs(websites: [String], apps: [String]) -> [String] {
        var seen = Set<String>(), out = [String]()
        for raw in websites + apps {
            let u = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !u.isEmpty, !(u.hasPrefix("app:") && u.count == 4), seen.insert(u.lowercased()).inserted else { continue }
            out.append(u)
        }
        return out
    }
}

/// One editable row in the website list of an edit form.
struct EditableURL: Identifiable, Hashable {
    var id = UUID()
    var text: String

    /// Rows for an item's websites, with one empty row when it has none so there is always a field to type in.
    static func rows(for item: VaultItem) -> [EditableURL] {
        let sites = item.websiteURLs.map { EditableURL(text: $0) }
        return sites.isEmpty ? [EditableURL(text: "")] : sites
    }
}

struct AIEvent: Codable, Identifiable, Hashable {
    enum Result: String, Codable { case waiting, allowedOnce, allowedWindow, denied, blocked, notFound, rateLimited }
    var id: UUID = UUID()
    var date: Date = Date()
    var client: String
    var site: String
    var reason: String
    var result: Result
    var revealed: Bool? = nil     // true when the password was handed over as text (read mode)

    var resultText: String {
        let shown = revealed == true && (result == .allowedOnce || result == .allowedWindow)
        if shown { return "Password shown" }
        switch result {
        case .waiting: return "Waiting"
        case .allowedOnce: return String(localized: "Allowed once")
        case .allowedWindow: return String(localized: "Site, few minutes")
        case .denied: return String(localized: "Denied by you")
        case .blocked: return "Blocked"
        case .notFound: return String(localized: "No match")
        case .rateLimited: return String(localized: "Paused, too many")
        }
    }
}

/// Everything that gets encrypted. Never written to disk in this form.
struct VaultPayload: Codable {
    var version: Int = 1
    var syncRevision: Int? = nil      // authenticated server version inside the sealed payload
    var items: [VaultItem] = []
    var aiLog: [AIEvent] = []
    var aiEnabled: Bool = false           // AI access is opt-in; set on the Mac, shown everywhere
    var aiEnabledChanged: Date? = nil     // when it last changed, so the newest choice syncs
    var masterChanged: Date? = nil        // last master password change or reset on any device; a linked
                                          // Chrome then drops its master-password unlock until linked again
    var autoLockSeconds: Int = 60         // the iPhone's Lock After choice (the Mac keeps its own)
    var autoLockChanged: Date? = nil      // when it last changed, so the newest choice reaches every iPhone
    var deleted: [String: Date]? = nil      // tombstones so deletions sync
    var devices: [SyncedDevice]? = nil     // devices that share this vault
    var quickUsernames: [String]? = nil   // your own emails and usernames, offered as one-tap chips
    var quickUsernamesChanged: Date? = nil
}

extension VaultPayload {
    /// The newest moment anything in this sealed copy changed, and the device seen most recently.
    /// Both come from inside the encrypted payload, so a sync server cannot change them; it can only
    /// hand over an older copy, which then shows an older date. Shown before a recovery-code join.
    var lastChange: (at: Date, device: String?)? {
        var dates: [Date] = items.map(\.modified) + items.compactMap(\.trashed)
        dates += (deleted ?? [:]).values
        dates += [masterChanged, aiEnabledChanged, quickUsernamesChanged, autoLockChanged].compactMap { $0 }
        let newestDevice = (devices ?? []).max { $0.lastSeen < $1.lastSeen }
        if let d = newestDevice { dates.append(d.lastSeen) }
        guard let at = dates.max() else { return nil }
        return (at, newestDevice?.name)
    }
}

struct SyncedDevice: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var platform: String     // "iPhone" or "Mac"
    var lastSeen: Date
}

enum Domain {
    /// Lower-cased host without "www.", from a URL or bare domain.
    static func host(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let h = URL(string: withScheme)?.host, h.contains(".") else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// The registrable part ("accounts.google.com" -> "google.com"). Simple two-label rule
    /// with a short list of common two-part suffixes.
    static func base(_ host: String) -> String {
        let parts = host.split(separator: ".")
        guard parts.count > 2 else { return host }
        let twoPart: Set<String> = ["co.uk", "com.au", "co.jp", "com.br", "co.nz", "org.uk", "gov.uk", "com.mx", "co.in"]
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if twoPart.contains(lastTwo) { return parts.suffix(3).joined(separator: ".") }
        return lastTwo
    }

    /// A saved host covers itself and its subdomains. Sibling hosts may belong to
    /// different owners on services such as github.io, so they never match.
    static func matches(saved: String, requested: String) -> Bool {
        let request = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.contains("://"), URLComponents(string: request)?.scheme?.lowercased() != "https" { return false }
        guard let s = host(from: saved), let r = host(from: requested) else { return false }
        return r == s || r.hasSuffix("." + s)
    }
}

extension VaultItem {
    /// False when there is nothing worth saving: no name, login details, websites, code, notes,
    /// field values or passkeys.
    var hasContent: Bool {
        let filled = { (s: String) in !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return filled(title) || filled(username) || filled(password) || urls.contains(where: filled) || filled(otp)
            || filled(notes) || fields.contains { filled($0.value) } || !(passkeys ?? []).isEmpty || !files.isEmpty
    }

    /// What an edit screen would save, with the password, websites and app links kept apart while editing.
    /// Comparing the draft of the edited copy with the draft of the original tells whether anything changed.
    static func editDraft(_ item: VaultItem, password: String, websites: [String], apps: [String]) -> VaultItem {
        var it = item
        if it.kind == .login {
            it.password = password
            it.urls = combinedURLs(websites: websites, apps: apps)
        }
        it.fields = it.fields.filter { !$0.value.isEmpty }
        return it
    }

    static func editDraft(_ item: VaultItem) -> VaultItem {
        editDraft(item, password: item.password, websites: EditableURL.rows(for: item).map(\.text), apps: item.appURLs)
    }

    /// What Save stores, the same on iPhone and Mac: the new password goes through `setPassword` (so the
    /// old one joins the history), websites and app links are joined, a login without a title takes the
    /// site's name, fields are formatted and empty ones dropped.
    static func finishedEdit(_ item: VaultItem, password: String, websites: [String], apps: [String]) -> VaultItem {
        var it = item
        if it.kind == .login {
            it.setPassword(password)
            it.urls = combinedURLs(websites: websites, apps: apps)
            let first = it.websiteURLs.first ?? ""
            if it.title.isEmpty { it.title = Domain.host(from: first).map(Domain.base) ?? first }
        }
        it.fields = it.formattedFields.filter { !$0.value.isEmpty }
        it.tags = it.tags.flatMap { VaultItem.tags(from: $0.joined(separator: ",")) }
        it.collection = it.collection.trimmingCharacters(in: .whitespaces)
        return it
    }
}

extension VaultItem {
    /// Reads items saved by any earlier version (and by the Chrome extension): every key except the id
    /// may be missing and takes its default. Keys this version does not know are ignored on read.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decodeIfPresent(ItemKind.self, forKey: .kind) ?? .login
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        urls = try c.decodeIfPresent([String].self, forKey: .urls) ?? []
        otp = try c.decodeIfPresent(String.self, forKey: .otp) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        fields = try c.decodeIfPresent([Field].self, forKey: .fields) ?? []
        collection = try c.decodeIfPresent(String.self, forKey: .collection) ?? ""
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        aiAllowed = try c.decodeIfPresent(Bool.self, forKey: .aiAllowed) ?? true
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date(timeIntervalSince1970: 0)
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? created
        passwordChanged = try c.decodeIfPresent(Date.self, forKey: .passwordChanged) ?? modified
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed)
        history = try c.decodeIfPresent([PasswordChange].self, forKey: .history) ?? []
        passkeys = try c.decodeIfPresent([Passkey].self, forKey: .passkeys)
        trashed = try c.decodeIfPresent(Date.self, forKey: .trashed)
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments)
        tags = try c.decodeIfPresent([String].self, forKey: .tags)
    }
}
