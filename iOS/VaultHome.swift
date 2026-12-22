import SwiftUI

// MARK: - Vault home

struct VaultHome: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @ObservedObject private var breaches = BreachState.shared
    var showHealth: () -> Void = {}
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var adding: VaultItem?
    @State private var selection: UUID?
    @State private var path: [UUID] = []
    /// Favorites section updates a moment after the last star tap, so rows don't jump under your finger
    /// while you star several in a row.
    @State private var shownFavorites: [UUID] = []
    @State private var favTask: Task<Void, Never>?
    @State private var importing = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("homeSort") private var sort: ItemSort = .name
    @State private var collection: String?
    /// Sort orders, flags and health, rebuilt only when the vault or breach results change.
    @State private var index = HomeIndex()

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", logins = "Logins", cards = "Cards", ids = "IDs", notes = "Notes"
        var id: Self { self }
        /// Short chip title; "Logins" is "Accesos" in Spanish here so five chips fit on an iPhone.
        var title: String {
            switch self {
            case .all: return String(localized: "All")
            case .logins: return String(localized: "filter.logins", defaultValue: "Logins")
            case .cards: return String(localized: "Cards")
            case .ids: return String(localized: "IDs")
            case .notes: return String(localized: "Notes")
            }
        }
        func matches(_ k: ItemKind) -> Bool {
            switch self {
            case .all: return true
            case .logins: return k == .login
            case .cards: return k == .card || k == .bank
            case .ids: return k == .identity
            case .notes: return k == .note || k == .personal
            }
        }
    }

    private var favoriteIDs: [UUID] { store.items.filter(\.favorite).map(\.id) }

    private var filtered: [VaultItem] {
        index.items(sort: sort, collection: collection, query: query) { filter.matches($0.kind) }
    }

    private func rebuildIndex() {
        index = HomeIndex(store.items, breached: breaches.breached)
        if let c = collection, !index.collections.contains(c) { collection = nil }
    }

    var body: some View {
        // Side by side only when there's real room (iPad, or the iPhone Duo opened wide) and something to
        // pick; otherwise one column, kept to a reading width.
        GeometryReader { geo in
            let wide = geo.size.width >= 760 && !store.items.isEmpty
            Group {
                if wide { split }
                else if geo.size.width >= 760 { stack.frame(maxWidth: 760).frame(maxWidth: .infinity).background(Ink.bg.ignoresSafeArea()) }
                else { stack }
            }
            .onChange(of: wide) { _, isWide in
                if isWide { selection = path.last ?? selection; path = [] }
                else { path = selection.map { [$0] } ?? [] }
            }
        }
        .onChange(of: store.items, initial: true) { _, _ in rebuildIndex() }
        .onChange(of: breaches.breached) { _, _ in rebuildIndex() }
        .onAppear {
            shownFavorites = favoriteIDs
            #if DEBUG
            if let t = DemoSeed.openTitle, selection == nil, let id = store.items.first(where: { $0.title == t })?.id {
                selection = id; path = [id]
            }
            #endif
        }
        .onChange(of: favoriteIDs) { _, ids in
            favTask?.cancel()
            favTask = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { shownFavorites = ids }
            }
        }
        .sheet(item: $adding) { item in NavigationStack { ItemEditView(item: item, isNew: true) }.modifier(PageSheet()) }
        .importFlow(isPresented: $importing)
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            decorated(list(selectable: false))
                .navigationDestination(for: UUID.self) { ItemDetailView(id: $0) }
        }
    }

    /// Two panes on the wide inner screen: the list on the left, the selected item on the right.
    private var split: some View {
        HStack(spacing: 0) {
            NavigationStack { decorated(list(selectable: true), keepTopBar: true) }
                .frame(width: 370)
            Rectangle().fill(Ink.line).frame(width: 0.5).ignoresSafeArea()
            NavigationStack {
                if let selection {
                    ItemDetailView(id: selection, onGone: { self.selection = nil }, keepTopBar: true).id(selection)
                } else {
                    ContentUnavailableView {
                        DialMark(progress: 0).frame(width: 56, height: 56)
                    } description: {
                        Text("Choose a login, card or note.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Ink.bg.ignoresSafeArea())
                }
            }
        }
    }

    private func decorated(_ content: some View, keepTopBar: Bool = false) -> some View {
        content
            .navigationTitle("Vault")
            .navigationBarTitleDisplayMode(.large)
            .modifier(Subtitle(text: subtitle))
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: typeSize.isAccessibilitySize ? Text("Search") : Text(String(AttributedString(localized: "Search ^[\(store.items.count) item](inflect: true)").characters)))
            .toolbar {
                // In the two-pane layout the side bar belongs to the item pane, so the list keeps
                // Lock and Add along its own top edge.
                if #available(iOS 27.1, *), keepTopBar {
                    ToolbarItem(placement: .topBarLeading) { lockButton }.axisBehavior(.horizontalOnly)
                    ToolbarItem(placement: .topBarTrailing) { sortMenu }.axisBehavior(.horizontalOnly)
                    ToolbarItem(placement: .primaryAction) { addMenu }.axisBehavior(.horizontalOnly)
                } else {
                    ToolbarItem(placement: .topBarLeading) { lockButton }
                    ToolbarItem(placement: .topBarTrailing) { sortMenu }
                    ToolbarItem(placement: .primaryAction) { addMenu }
                }
            }
    }

    private var lockButton: some View {
        Button { store.lock() } label: { Label("Lock", systemImage: "lock") }
    }

    /// Sort order and collection filter. The icon fills in while a collection is chosen.
    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(ItemSort.allCases) { Text($0.title).tag($0) }
            }
            if !index.collections.isEmpty {
                Picker("Collection or Tag", selection: $collection) {
                    Text("Everything").tag(String?.none)
                    ForEach(index.collections, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
        } label: {
            Label("Sort and Filter", systemImage: collection == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue([sort.title, collection].compactMap { $0 }.joined(separator: ", "))
    }

    private var subtitle: String {
        sync.enabled ? sync.summary : ""
    }

    private func list(selectable: Bool) -> some View {
        let items = filtered
        let flagged = index.attention
        let report = index.report
        let recent = index.recent
        let browsing = query.isEmpty && filter == .all && collection == nil
        let byID = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let favs = shownFavorites.compactMap { byID[$0] }.sorted(by: ItemSort.byName)

        return List {
            Section {
                InkSegmented(selection: $filter, options: Filter.allCases) { $0.title }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
            }
            if browsing && report.toFix > 0 {
                Section {
                    Button(action: showHealth) {
                        HStack(spacing: 12) {
                            MiniDial(progress: Double(report.score) / 100, label: "\(report.toFix)", size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(report.toFix == 1 ? String(localized: "Login to fix") : String(localized: "Logins to fix"))
                                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1).font(.body.weight(.medium)).foregroundStyle(Ink.text)
                                let parts = [report.breached.isEmpty ? nil : String(localized: "\(report.breached.count) breached"),
                                             report.reusedCount == 0 ? nil : String(localized: "\(report.reusedCount) reused"),
                                             report.weak.isEmpty ? nil : String(localized: "\(report.weak.count) weak")].compactMap { $0 }.joined(separator: ", ")
                                Text(parts).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).font(.subheadline).foregroundStyle(Ink.mid)
                                if breaches.checkedAt == nil {
                                    Text("Not yet checked for breaches").font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Ink.row)
                }
            }
            if browsing && !favs.isEmpty { itemSection("Favorites", favs, flagged, selectable) }
            if browsing && !recent.isEmpty { itemSection("Recent", recent, flagged, selectable) }
            if query.isEmpty && sort == .name {
                ForEach(groups(items), id: \.0) { letter, group in
                    itemSection(letter, group, flagged, selectable).modifier(SectionIndex(letter: letter))
                }
            } else if query.isEmpty && !items.isEmpty {
                itemSection(collection ?? sort.title, items, flagged, selectable)
            } else if !items.isEmpty {
                itemSection("Results", items, flagged, selectable)
            }
        }
        .inkList()
        .listSectionSpacing(.compact)
        .modifier(SectionIndexVisible(on: !selectable && sort == .name && query.isEmpty && items.count >= 40))
        .overlay {
            if store.items.isEmpty {
                FirstRunView(importPasswords: { importing = true }, addLogin: { adding = VaultItem(kind: .login) })
            } else if !query.isEmpty && items.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if query.isEmpty && items.isEmpty, let collection {
                ContentUnavailableView("Nothing in \(collection)", systemImage: "tray")
            } else if query.isEmpty && items.isEmpty {
                ContentUnavailableView("No \(filter.rawValue.lowercased()) yet", systemImage: "tray")
            }
        }
    }

    private func itemSection(_ title: String, _ items: [VaultItem], _ flagged: Set<UUID>, _ selectable: Bool) -> some View {
        Section {
            ForEach(items) { item in
                Group {
                    if selectable {
                        Button { selection = item.id } label: { ItemRow(item: item, needsAttention: flagged.contains(item.id)) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == item.id ? .isSelected : [])
                    } else {
                        Button { path.append(item.id) } label: { ItemRow(item: item, needsAttention: flagged.contains(item.id)) }
                            .buttonStyle(.plain)
                    }
                }
                    .listRowBackground(selectable && selection == item.id ? Ink.panelHi : Ink.row)
                    .swipeActions(edge: .leading) {
                        Button { store.toggleFavorite(item.id) } label: {
                            Label(item.favorite ? "Unfavorite" : "Favorite", systemImage: item.favorite ? "star.slash" : "star.fill")
                        }
                        .tint(Ink.amber)
                    }
                    // Delete goes to the Trash with an Undo bar, so a full swipe is safe.
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { store.delete(item.id) } label: { Label("Delete", systemImage: "trash") }
                        if !item.password.isEmpty {
                            Button { Clipboard.copy(item.password); store.markUsed(item.id) } label: { Label("Copy Password", systemImage: "key") }
                                .tint(Ink.panelHi)
                        }
                    }
                    .contextMenu {
                        if !item.username.isEmpty {
                            Button { Clipboard.copy(item.username) } label: { Label("Copy Username", systemImage: "person") }
                        }
                        if !item.password.isEmpty {
                            Button { Clipboard.copy(item.password); store.markUsed(item.id) } label: { Label("Copy Password", systemImage: "key") }
                        }
                        Button { store.toggleFavorite(item.id) } label: {
                            Label(item.favorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"), systemImage: item.favorite ? "star.slash" : "star")
                        }
                    }
            }
        } header: {
            Text(LocalizedStringKey(title))
        }
    }

    private func groups(_ items: [VaultItem]) -> [(String, [VaultItem])] {
        var order: [String] = []
        var map: [String: [VaultItem]] = [:]
        for it in items {
            let ch = it.displayName.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
            if map[ch] == nil { order.append(ch) }
            map[ch, default: []].append(it)
        }
        return order.map { ($0, map[$0]!) }
    }

    private var addMenu: some View {
        Menu {
            ForEach(ItemKind.allCases) { k in
                Button { adding = VaultItem(kind: k) } label: { Label(k.singular, systemImage: k.symbol) }
            }
            Divider()
            Button { adding = VaultItem(kind: .login, title: "", otp: "scan") } label: { Label("Scan a 2FA QR Code", systemImage: "qrcode.viewfinder") }
        } label: {
            Label("Add Item", systemImage: "plus")
        }
    }
}

/// Navigation subtitle where the system supports it.
private struct Subtitle: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !text.isEmpty { content.navigationSubtitle(text) } else { content }
    }
}

/// A–Z index down the side of the list where the system supports it.
private struct SectionIndex: ViewModifier {
    let letter: String
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.sectionIndexLabel(letter) } else { content }
    }
}

private struct SectionIndexVisible: ViewModifier {
    var on = true
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.listSectionIndexVisibility(on ? .visible : .hidden) } else { content }
    }
}
