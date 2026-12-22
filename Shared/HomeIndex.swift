import Foundation

/// How the item list is ordered.
enum ItemSort: String, CaseIterable, Identifiable {
    case name, recentlyUsed, recentlyChanged
    var id: Self { self }
    var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .recentlyUsed: return String(localized: "Recently Used")
        case .recentlyChanged: return String(localized: "Recently Changed")
        }
    }

    static func byName(_ a: VaultItem, _ b: VaultItem) -> Bool {
        let c = a.displayName.localizedCaseInsensitiveCompare(b.displayName)
        return c == .orderedSame ? a.username < b.username : c == .orderedAscending
    }

    func sorted(_ items: [VaultItem]) -> [VaultItem] {
        switch self {
        case .name: return items.sorted(by: ItemSort.byName)
        case .recentlyUsed:
            // Never-used items go last, in name order.
            return items.sorted { a, b in
                switch (a.lastUsed, b.lastUsed) {
                case let (x?, y?): return x == y ? ItemSort.byName(a, b) : x > y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return ItemSort.byName(a, b)
                }
            }
        case .recentlyChanged: return items.sorted { $0.modified == $1.modified ? ItemSort.byName($0, $1) : $0.modified > $1.modified }
        }
    }
}

/// Everything the home list derives from the vault, worked out once when the vault changes instead of
/// on every redraw (typing in search, swiping a row): the three sort orders, collections, the logins
/// to flag, and the health summary.
struct HomeIndex {
    private(set) var orders: [ItemSort: [VaultItem]] = [:]
    private(set) var collections: [String] = []
    private(set) var attention: Set<UUID> = []
    private(set) var report = HealthReport()
    private(set) var recent: [VaultItem] = []

    init() {}

    init(_ items: [VaultItem], breached: Set<UUID>) {
        for s in ItemSort.allCases { orders[s] = s.sorted(items) }
        // Collections and tags together, each shown once whatever its capitals.
        var byKey = [String: String]()
        for it in items { for l in it.labels where byKey[l.lowercased()] == nil { byKey[l.lowercased()] = l } }
        collections = byKey.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let logins = items.filter { $0.kind == .login && !$0.password.isEmpty }
        var count = [String: Int]()
        for l in logins { count[l.password, default: 0] += 1 }
        attention = Set(logins.filter { count[$0.password, default: 0] > 1 || PasswordGenerator.strength($0.password) == .weak }.map(\.id))
        report = HealthReport.build(items, breachedIDs: breached)
        recent = Array((orders[.recentlyUsed] ?? []).prefix { $0.lastUsed != nil }.prefix(4))
    }

    /// The list for a sort, collection or tag, and search. Collection nil means all.
    func items(sort: ItemSort, collection: String?, query: String, matches: (VaultItem) -> Bool = { _ in true }) -> [VaultItem] {
        var list = (orders[sort] ?? []).filter(matches)
        if let collection {
            let k = collection.lowercased()
            list = list.filter { $0.labels.contains { $0.lowercased() == k } }
        }
        if query.hasPrefix("#"), query.count > 1 {
            // "#travel" finds items tagged travel (or in the Travel collection), and nothing else.
            let k = query.dropFirst().lowercased()
            list = list.filter { $0.labels.contains { $0.lowercased().hasPrefix(k) } }
        } else if !query.isEmpty {
            let q = query.lowercased()
            list = list.filter { $0.displayName.lowercased().contains(q) || $0.title.lowercased().contains(q) || $0.username.lowercased().contains(q)
                || $0.urls.joined().lowercased().contains(q) || $0.notes.lowercased().contains(q)
                || $0.labels.contains { $0.lowercased().contains(q) } }
        }
        return list
    }
}

extension VaultItem {
    /// The page "Open Website" goes to: the first saved website as an https (or http) address.
    /// App entries and anything that is not a web address are never opened.
    var websiteURL: URL? {
        for raw in urls {
            let s = raw.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, !s.lowercased().hasPrefix("app:") else { continue }
            if let u = URL(string: s), let scheme = u.scheme?.lowercased() {
                if (scheme == "https" || scheme == "http"), u.host?.isEmpty == false { return u }
                continue
            }
            if let host = Domain.host(from: s), let u = URL(string: "https://\(host)") { return u }
        }
        return nil
    }
}
