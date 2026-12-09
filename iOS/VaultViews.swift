import SwiftUI

struct MainTabs: View {
    @ObservedObject var inbox = ExchangeInbox.shared
    @State private var tab: Int = {
        #if DEBUG
        return DemoSeed.tab ?? 0
        #else
        return 0
        #endif
    }()

    var body: some View {
        tabs
            .onAppear { inbox.fetchIfNeeded() }
            .onChange(of: inbox.token) { _, _ in inbox.fetchIfNeeded() }
            .alert("Transfer did not finish", isPresented: Binding(get: { inbox.error != nil }, set: { if !$0 { inbox.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(inbox.error ?? "") }
            .sheet(item: $inbox.result) { r in
                NavigationStack { ImportReview(result: r) { inbox.result = nil } }
            }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            VaultHome(showHealth: { tab = 1 })
                .tabItem { Label("Vault", systemImage: "dial.medium") }.tag(0)
            HealthView().readableColumn()
                .tabItem { Label("Health", systemImage: "checkmark.shield.fill") }.tag(1)
            GeneratorView().readableColumn()
                .tabItem { Label("Generator", systemImage: "dice.fill") }.tag(2)
            SettingsView().readableColumn()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(3)
        }
    }
}

// MARK: - Shared pieces

extension View {
    /// Keeps a whole screen, title included, to a comfortable reading width on the wide inner screen.
    func readableColumn() -> some View {
        frame(maxWidth: 760).frame(maxWidth: .infinity).background(Ink.bg.ignoresSafeArea())
    }

    /// Dark grouped list on Vault's background.
    func inkList() -> some View {
        modifier(InkList())
    }
}

/// Grouped list on Vault's background, with room to scroll clear of the tab bar.
private struct InkList: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 32, for: .scrollContent)
            .background(Ink.bg.ignoresSafeArea())
    }
}

/// Letter tile for a login, or the item type's symbol for cards, IDs and notes.
struct Monogram: View {
    let item: VaultItem
    var size: CGFloat = 36
    var attention = false

    /// Tiles stay neutral: the FIX tag is the one signal that a login needs work.
    private var letterTone: Color { Ink.text }
    private var tickTone: Color { Ink.amber.opacity(0.45) }

    /// "GP" for Google Personal, "G" for GitHub: two words give two letters.
    private var initials: String {
        let words = item.displayName.split(whereSeparator: { $0 == " " || $0 == "-" }).filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? String(item.displayName.prefix(1)).uppercased() : letters
    }

    var body: some View {
        ZStack {
            // The site's own little dial: a ring of ticks in its tone, index tick lit.
            Circle().fill(Ink.row)
            if item.kind == .login {
                DialMark(progress: 0, unlit: Ink.line, index: tickTone, showsCenter: false, weight: 0.045, indexReach: 0.9)
            }
            if item.kind != .login {
                DialMark(progress: 0, unlit: Ink.line, index: Ink.muted, showsCenter: false, weight: 0.045, indexReach: 0.9)
            }
            if item.kind == .login {
                Text(initials)
                    .font(.mono(size * (initials.count > 1 ? 0.3 : 0.4), .medium))
                    .foregroundStyle(letterTone)
            } else {
                Image(systemName: item.kind.symbol)
                    .font(.system(size: size * 0.34, weight: .medium))
                    .foregroundStyle(Ink.mid)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One login, card or note in a list.
struct ItemRow: View {
    @EnvironmentObject var store: VaultStore
    let item: VaultItem
    /// Pass when known (the home list precomputes it); otherwise worked out here.
    var needsAttention: Bool? = nil

    var body: some View {
        HStack(spacing: 12) {
            Monogram(item: item, attention: attention)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName).font(.body.weight(.medium)).foregroundStyle(Ink.text).lineLimit(1)
                    if attention { Tag(text: "FIX", solid: false).accessibilityHidden(true) }
                }
                // The subdomain only helps when the name came from the web address; a name you chose says enough.
                let hint = item.title.isEmpty || item.title.contains(".") ? item.hostHint ?? "" : ""
                let line = [secondLine, hint].filter { !$0.isEmpty }.joined(separator: " · ")
                if !line.isEmpty {
                    Text(line).font(.subheadline).foregroundStyle(Ink.mid).lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            // Only favorites carry a star; adding one is a swipe, a long press or the star on the item itself.
            if item.favorite {
                Button { store.toggleFavorite(item.id) } label: {
                    Image(systemName: "star.fill").font(.body).foregroundStyle(Ink.amber)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(item.displayName) from Favorites")
            } else {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(attention ? "Password needs attention" : "")
    }

    private var secondLine: String {
        switch item.kind {
        case .login: return item.username
        case .card, .bank: return item.subtitle.replacingOccurrences(of: "Ending in ", with: "•••• ")
        default: return item.subtitle.isEmpty ? item.kind.singular : item.subtitle
        }
    }

    private var attention: Bool {
        if let needsAttention { return needsAttention }
        guard item.kind == .login, !item.password.isEmpty else { return false }
        return PasswordGenerator.strength(item.password) == .weak
            || store.items.contains { $0.id != item.id && $0.kind == .login && $0.password == item.password }
    }
}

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

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", logins = "Logins", cards = "Cards", ids = "IDs", notes = "Notes"
        var id: Self { self }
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
        var list = store.items.filter { filter.matches($0.kind) }
        if !query.isEmpty {
            let q = query.lowercased()
            list = list.filter { $0.displayName.lowercased().contains(q) || $0.title.lowercased().contains(q) || $0.username.lowercased().contains(q) || $0.urls.joined().lowercased().contains(q) || $0.notes.lowercased().contains(q) }
        }
        return list.sorted { a, b in
            let c = a.displayName.localizedCaseInsensitiveCompare(b.displayName)
            return c == .orderedSame ? a.username < b.username : c == .orderedAscending
        }
    }

    private var recent: [VaultItem] {
        Array(store.items.filter { $0.lastUsed != nil }.sorted { $0.lastUsed! > $1.lastUsed! }.prefix(4))
    }

    var body: some View {
        // Side by side only when there's real room (the iPhone Duo opened wide); otherwise one column.
        GeometryReader { geo in
            let wide = geo.size.width >= 760
            Group {
                if wide { split } else { stack }
            }
            .onChange(of: wide) { _, isWide in
                if isWide { selection = path.last ?? selection; path = [] }
                else { path = selection.map { [$0] } ?? [] }
            }
        }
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
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(store.items.count) item\(store.items.count == 1 ? "" : "s")")
            .toolbar {
                // In the two-pane layout the side bar belongs to the item pane, so the list keeps
                // Lock and Add along its own top edge.
                if #available(iOS 27.1, *), keepTopBar {
                    ToolbarItem(placement: .topBarLeading) { lockButton }.axisBehavior(.horizontalOnly)
                    ToolbarItem(placement: .primaryAction) { addMenu }.axisBehavior(.horizontalOnly)
                } else {
                    ToolbarItem(placement: .topBarLeading) { lockButton }
                    ToolbarItem(placement: .primaryAction) { addMenu }
                }
            }
    }

    private var lockButton: some View {
        Button { store.lock() } label: { Label("Lock", systemImage: "lock") }
    }

    private var subtitle: String {
        sync.enabled ? sync.summary : ""
    }

    private func list(selectable: Bool) -> some View {
        let items = filtered
        let flagged = attentionIDs
        let report = HealthReport.build(store.items, breachedIDs: breaches.breached)
        let browsing = query.isEmpty && filter == .all
        let favs = shownFavorites.compactMap { id in store.items.first { $0.id == id } }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        return List {
            Section {
                InkSegmented(selection: $filter, options: Filter.allCases) { $0.rawValue }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
            }
            if browsing && report.toFix > 0 {
                Section {
                    Button(action: showHealth) {
                        HStack(spacing: 12) {
                            MiniDial(progress: Double(report.score) / 100, label: "\(report.toFix)", size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(report.toFix == 1 ? "Login to fix" : "Logins to fix")
                                    .lineLimit(1).font(.body.weight(.medium)).foregroundStyle(Ink.text)
                                let parts = [report.breached.isEmpty ? nil : "\(report.breached.count) breached",
                                             report.reusedCount == 0 ? nil : "\(report.reusedCount) reused",
                                             report.weak.isEmpty ? nil : "\(report.weak.count) weak"].compactMap { $0 }.joined(separator: ", ")
                                Text(parts).lineLimit(1).font(.subheadline).foregroundStyle(Ink.mid)
                                if breaches.checkedAt == nil {
                                    Text("Not yet checked for breaches").lineLimit(1).font(.footnote).foregroundStyle(Ink.muted)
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
            if query.isEmpty {
                ForEach(groups(items), id: \.0) { letter, group in
                    itemSection(letter, group, flagged, selectable).modifier(SectionIndex(letter: letter))
                }
            } else if !items.isEmpty {
                itemSection("Results", items, flagged, selectable)
            }
        }
        .inkList()
        .listSectionSpacing(.compact)
        .modifier(SectionIndexVisible(on: !selectable && items.count >= 40))
        .overlay {
            if store.items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing here yet", systemImage: "key")
                } description: {
                    Text("Tap + to add a login, or move everything from Dashlane in Settings.")
                }
            } else if !query.isEmpty && items.isEmpty {
                ContentUnavailableView.search(text: query)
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
                    .contextMenu {
                        if !item.username.isEmpty {
                            Button { Clipboard.copy(item.username) } label: { Label("Copy Username", systemImage: "person") }
                        }
                        if !item.password.isEmpty {
                            Button { Clipboard.copy(item.password); store.markUsed(item.id) } label: { Label("Copy Password", systemImage: "key") }
                        }
                        Button { store.toggleFavorite(item.id) } label: {
                            Label(item.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.favorite ? "star.slash" : "star")
                        }
                    }
            }
        } header: {
            Text(title)
        }
    }

    /// Logins that are reused or weak, worked out once per render instead of per row.
    private var attentionIDs: Set<UUID> {
        let logins = store.items.filter { $0.kind == .login && !$0.password.isEmpty }
        var count = [String: Int]()
        for l in logins { count[l.password, default: 0] += 1 }
        return Set(logins.filter { count[$0.password, default: 0] > 1 || PasswordGenerator.strength($0.password) == .weak }.map(\.id))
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

// MARK: - Item detail

struct ItemDetailView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    /// Called when the item is deleted, for the two-pane layout. Otherwise the view pops itself.
    var onGone: (() -> Void)? = nil
    /// Two-pane layout: keep Favourite and Edit along the pane's top edge, since the side bar holds the tabs.
    var keepTopBar = false
    @State private var reveal = false
    @State private var editing = false
    @State private var showHistory = false
    @State private var copied: String?

    private var item: VaultItem? { store.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let item { content(item) } else { Ink.bg.ignoresSafeArea() }
        }
        // Once the login is deleted, go straight back to the list.
        .onChange(of: item == nil) { _, gone in if gone { if let onGone { onGone() } else { dismiss() } } }
        .onAppear { if item == nil { if let onGone { onGone() } else { dismiss() } } }
        .dismissesKeyboard()
        .navigationTitle(item?.displayName ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(HideBarTitle())
        .toolbar {
            if let item {
                if #available(iOS 27.1, *), keepTopBar {
                    ToolbarItem(placement: .topBarTrailing) { favoriteButton(item) }.axisBehavior(.horizontalOnly)
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) { editButton }.axisBehavior(.horizontalOnly)
                } else {
                    ToolbarItem(placement: .topBarTrailing) { favoriteButton(item) }
                    if #available(iOS 26.0, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                    ToolbarItem(placement: .topBarTrailing) { editButton }
                }
            }
        }
        .onDisappear { reveal = false }
        .sensoryFeedback(.success, trigger: copied)
        #if DEBUG
        .task { if DemoSeed.edit { editing = true } }
        #endif
    }

    private func favoriteButton(_ item: VaultItem) -> some View {
        Button { store.toggleFavorite(item.id) } label: {
            Label(item.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.favorite ? "star.fill" : "star")
        }
        .tint(Ink.amber)
    }

    private var editButton: some View { Button("Edit", systemImage: "pencil") { editing = true } }

    @ViewBuilder
    private func content(_ item: VaultItem) -> some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Monogram(item: item, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(.title2.weight(.bold)).foregroundStyle(Ink.text)
                            .lineLimit(2).accessibilityAddTraits(.isHeader)
                        Text(item.collection.isEmpty ? item.kind.singular : "\(item.kind.singular) · \(item.collection)")
                            .font(.subheadline).foregroundStyle(Ink.mid)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0))
            }
            if let totp = TOTP(item.otp) {
                Section { CodeRow(totp: totp) { copied = "code" + UUID().uuidString }.listRowBackground(Ink.row) }
            }
            fieldsSection(item)
            if item.kind == .login && !item.password.isEmpty { securitySection(item) }
            if !item.notes.isEmpty {
                Section("Notes") {
                    Text(item.notes).font(.body).foregroundStyle(Ink.text).textSelection(.enabled)
                        .listRowBackground(Ink.row)
                }
            }
            if item.kind.aiEligible {
                Section {
                    InkToggle(isOn: Binding(get: { item.aiAllowed }, set: { v in var it = item; it.aiAllowed = v; store.upsert(it) }),
                              label: "Claude may request this login")
                        .listRowBackground(Ink.row)
                } footer: {
                    Text("Every request asks for Touch ID on your Mac.")
                }
            }
            if !item.history.isEmpty {
                Section {
                    Button { showHistory = true } label: {
                        HStack {
                            Text("Password History").foregroundStyle(Ink.text)
                            Spacer()
                            Text("\(item.history.count)").foregroundStyle(Ink.muted)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Ink.row)
                }
            }
        }
        .inkList()
        .sheet(isPresented: $editing) { NavigationStack { ItemEditView(item: item, isNew: false) }.modifier(PageSheet()) }
        .sheet(isPresented: $showHistory) { NavigationStack { HistoryView(item: item) } }
    }

    private func fieldsSection(_ item: VaultItem) -> some View {
        var rows: [(String, String, Bool)] = []
        if !item.username.isEmpty { rows.append(("Username", item.username, false)) }
        if !item.password.isEmpty { rows.append(("Password", item.password, true)) }
        for u in item.urls { rows.append(("Website", u, false)) }
        for f in item.formattedFields { rows.append((f.label, f.value, f.secret)) }
        return Section {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.0).font(.footnote).foregroundStyle(Ink.muted)
                        Text(r.2 && !reveal ? String(repeating: "•", count: 12) : r.1)
                            .font(r.2 && reveal ? .mono(17, relativeTo: .body) : r.2 ? .system(size: 17, weight: .black) : .body).tracking(r.2 && !reveal ? 1 : 0)
                            .foregroundStyle(Ink.text)
                            .textSelection(.enabled)
                            .accessibilityLabel(r.2 && !reveal ? "Hidden" : r.1)
                    }
                    Spacer(minLength: 8)
                    if r.2 {
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash" : "eye").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                        .accessibilityLabel(reveal ? "Hide \(r.0.lowercased())" : "Show \(r.0.lowercased())")
                    }
                    Button {
                        Clipboard.copy(r.1)
                        if r.0 == "Password" { store.markUsed(item.id) }
                        copied = r.0 + UUID().uuidString
                    } label: {
                        Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                    .accessibilityLabel("Copy \(r.0.lowercased())")
                }
                .listRowBackground(Ink.row)
            }
        }
    }

    private func securitySection(_ item: VaultItem) -> some View {
        let s = PasswordGenerator.strength(item.password)
        let bits = Int(PasswordGenerator.entropy(item.password))
        let uses = store.items.filter { $0.kind == .login && $0.password == item.password }.count
        let old = item.passwordChanged < Date().addingTimeInterval(-2 * 365 * 86_400)
        return Section("Password Security") {
            HStack(spacing: 12) {
                MiniDial(progress: min(Double(bits) / 80, 1), tone: s == .weak ? Ink.red : Ink.amber, size: 22)
                Text(s.rawValue.capitalized).foregroundStyle(s == .weak ? Ink.amber : Ink.text)
                Spacer()
                Text("\(bits) BITS").font(.mono(13, .medium, relativeTo: .footnote)).tracking(1).foregroundStyle(Ink.mid)
            }
            .listRowBackground(Ink.row)
            .accessibilityElement(children: .combine)
            fact(uses > 1 ? "exclamationmark.triangle" : "checkmark.circle", uses > 1,
                 uses > 1 ? "Reused" : "Unique", uses > 1 ? "On \(uses) sites" : "Only here")
            fact(old ? "clock.badge.exclamationmark" : "clock", old,
                 old ? "Older than 2 years" : "Changed", item.passwordChanged.formatted(.relative(presentation: .named)).capitalizedFirst)
        }
    }

    private func fact(_ symbol: String, _ warn: Bool, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(warn ? Ink.amber : Ink.muted).frame(width: 22)
            Text(title).foregroundStyle(warn ? Ink.amber : Ink.text)
            Spacer()
            Text(value).foregroundStyle(Ink.muted)
        }
        .listRowBackground(Ink.row)
        .accessibilityElement(children: .combine)
    }
}

/// The one-time code: the countdown is the dial from the app icon, emptying clockwise.
struct CodeRow: View {
    let totp: TOTP
    var onCopy: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let code = totp.code(at: ctx.date)
            let left = totp.secondsLeft(at: ctx.date)
            Button { Clipboard.copy(code); onCopy() } label: {
                HStack(spacing: 14) {
                    ZStack {
                        DialMark(ticks: totp.period, progress: Double(left) / Double(totp.period),
                                 lit: left <= 5 ? Ink.red : Ink.amber, unlit: Ink.line, index: nil, showsCenter: false)
                        Text("\(left)").font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(left <= 5 ? Ink.red : Ink.mid)
                            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    }
                    .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("One-time code").font(.footnote).foregroundStyle(Ink.muted)
                        Text(TOTP.pretty(code)).font(.mono(32, .medium, relativeTo: .title)).tracking(2)
                            .foregroundStyle(Ink.amber).minimumScaleFactor(0.6).lineLimit(1)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "doc.on.doc").foregroundStyle(Ink.mid).frame(width: 44, height: 44)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("One-time code \(code), \(left) seconds left")
            .accessibilityHint("Copies the code")
        }
    }
}

struct HistoryView: View {
    let item: VaultItem
    @Environment(\.dismiss) var dismiss
    @State private var reveal: Set<Int> = []
    var body: some View {
        List {
            Section {
                ForEach(Array(item.history.enumerated()), id: \.offset) { i, h in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(reveal.contains(i) ? h.password : String(repeating: "•", count: 12))
                                .font(.mono(17, relativeTo: .body)).foregroundStyle(Ink.text).textSelection(.enabled)
                            Text("Used until \(h.changed.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        Button { if reveal.contains(i) { reveal.remove(i) } else { reveal.insert(i) } } label: {
                            Image(systemName: reveal.contains(i) ? "eye.slash" : "eye").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                        .accessibilityLabel(reveal.contains(i) ? "Hide password" : "Show password")
                    }
                    .listRowBackground(Ink.row)
                }
            } footer: {
                Text("Earlier passwords for \(item.displayName), newest first.")
            }
        }
        .inkList()
        .navigationTitle("Password History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
    }
}

// MARK: - Edit

/// Form row with a small label over the field.
struct LabeledField<Field: View>: View {
    let label: String
    @ViewBuilder var field: Field
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(Ink.muted)
            field.foregroundStyle(Ink.text)
        }
        .padding(.vertical, 2)
    }
}

struct ItemEditView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State var item: VaultItem
    let isNew: Bool
    @State private var newPassword = ""
    @State private var url = ""
    @State private var confirmDelete = false
    @State private var scanning = false
    @State private var scanningCard = false
    @State private var scanningLicense = false
    @State private var genOptions = PasswordGenerator.saved
    @State private var showGen = false

    init(item: VaultItem, isNew: Bool) {
        var it = item
        let wantsScan = it.otp == "scan"
        if wantsScan { it.otp = "" }
        _item = State(initialValue: it)
        self.isNew = isNew
        _newPassword = State(initialValue: it.password)
        _url = State(initialValue: it.urls.first ?? "")
        _scanning = State(initialValue: wantsScan)
    }

    var body: some View {
        Form {
            Section {
                LabeledField(label: "Title") {
                    TextField("", text: $item.title, prompt: Text(item.kind == .login ? "Site or app name" : item.kind.singular).foregroundStyle(Ink.muted))
                }
                .listRowBackground(Ink.row)
                if item.kind == .login {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledField(label: "Username or email") {
                            TextField("", text: $item.username)
                                .textContentType(.username).keyboardType(.emailAddress)
                        }
                        UsernameChips(username: $item.username, inset: 0)
                    }
                    .listRowBackground(Ink.row)
                    HStack(alignment: .bottom) {
                        LabeledField(label: "Password") {
                            TextField("", text: $newPassword, axis: .vertical).font(.mono(17, relativeTo: .body))
                        }
                        Button { newPassword = PasswordGenerator.make(genOptions); withAnimation { showGen = true } } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.amber)
                        .accessibilityLabel("Generate a new password")
                    }
                    .listRowBackground(Ink.row)
                    if showGen {
                        GeneratorControls(options: $genOptions)
                            .onChange(of: genOptions) { _, o in newPassword = PasswordGenerator.make(o) }
                            .listRowBackground(Ink.row)
                    }
                    LabeledField(label: "Website") {
                        TextField("", text: $url, prompt: Text("example.com").foregroundStyle(Ink.muted))
                            .keyboardType(.URL)
                    }
                    .listRowBackground(Ink.row)
                }
            }
            if item.kind == .login {
                Section {
                    HStack(alignment: .bottom) {
                        LabeledField(label: "2FA setup key") {
                            TextField("", text: $item.otp, prompt: Text("Optional").foregroundStyle(Ink.muted)).font(.mono(17, relativeTo: .body))
                        }
                        Button { scanning = true } label: {
                            Image(systemName: "qrcode.viewfinder").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.amber)
                        .accessibilityLabel("Scan 2FA QR code")
                    }
                    .listRowBackground(Ink.row)
                } footer: {
                    Text("Scan the QR code a site shows when you turn on two-factor sign-in, and Vault makes the codes.")
                }
            }
            if item.kind == .card || item.kind == .identity {
                Section {
                    Button { if item.kind == .card { scanningCard = true } else { scanningLicense = true } } label: {
                        Label(item.kind == .card ? "Scan Card with Camera" : "Scan Driver's License",
                              systemImage: item.kind == .card ? "creditcard.viewfinder" : "barcode.viewfinder")
                    }
                    .foregroundStyle(Ink.amber)
                    .listRowBackground(Ink.row)
                }
            }
            if item.kind != .login && item.kind != .note {
                Section {
                    ForEach($item.fields) { $f in
                        LabeledField(label: f.label.isEmpty ? "Field" : f.label) {
                            TextField("", text: $f.value).font(f.secret ? .mono(17, relativeTo: .body) : .body)
                        }
                        .onChange(of: f.value) { _, v in
                            let n = FieldFormat.apply(v, label: f.label, kind: item.kind,
                                                      idType: item.fields.first(where: { $0.label == "Type" })?.value ?? "")
                            if n != v { f.value = n }
                        }
                        .listRowBackground(Ink.row)
                    }
                    Button { item.fields.append(.init(label: "Other", value: "")) } label: {
                        Label("Add Field", systemImage: "plus.circle.fill")
                    }
                    .foregroundStyle(Ink.amber)
                    .listRowBackground(Ink.row)
                }
                .onAppear { if item.fields.isEmpty { item.fields = defaultFields(item.kind) } }
            }
            Section {
                LabeledField(label: "Notes") {
                    TextField("", text: $item.notes, axis: .vertical).lineLimit(3...12)
                }
                .listRowBackground(Ink.row)
                LabeledField(label: "Collection") {
                    TextField("", text: $item.collection, prompt: Text("Optional, like Work").foregroundStyle(Ink.muted))
                }
                .listRowBackground(Ink.row)
            }
            if !isNew {
                Section {
                    Button("Delete \(item.kind.singular)", role: .destructive) { confirmDelete = true }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Ink.row)
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .inkList()
        .dismissesKeyboard()
        .navigationTitle(isNew ? "New \(item.kind.singular)" : "Edit \(item.kind.singular)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { SaveButton(action: save) }
        }
        .confirmationDialog("Delete this item? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.delete(item.id); dismiss() }
        }
        .fullScreenCover(isPresented: $scanningCard) {
            CardScannerView(mode: .card, onCard: { r in scanningCard = false; apply(r) }, onCancel: { scanningCard = false })
        }
        .fullScreenCover(isPresented: $scanningLicense) {
            CardScannerView(mode: .license, onLicense: { r in scanningLicense = false; apply(r) }, onCancel: { scanningLicense = false })
        }
        .sheet(isPresented: $scanning) {
            QRScannerView { code in
                scanning = false
                guard let code else { return }
                item.otp = code
                if let comps = URLComponents(string: code), let label = comps.path.split(separator: "/").last {
                    let parts = label.removingPercentEncoding?.split(separator: ":") ?? []
                    if item.title.isEmpty, let issuer = comps.queryItems?.first(where: { $0.name == "issuer" })?.value ?? parts.first.map(String.init) { item.title = issuer }
                    if item.username.isEmpty, parts.count > 1 { item.username = String(parts[1]).trimmingCharacters(in: .whitespaces) }
                }
            }
        }
    }

    private func setField(_ label: String, _ value: String?, secret: Bool = false) {
        guard let value, !value.isEmpty else { return }
        if item.fields.isEmpty { item.fields = defaultFields(item.kind) }
        if let i = item.fields.firstIndex(where: { $0.label == label }) { item.fields[i].value = value }
        else { item.fields.append(.init(label: label, value: value, secret: secret)) }
    }

    /// Fills the card from a scan. The security code is never read: type it from the back.
    private func apply(_ r: CardScan.Result) {
        setField("Number", FieldFormat.card(r.number), secret: true)
        setField("Expires", r.expires)
        setField("Name on card", r.name)
        if item.title.isEmpty { item.title = "\(r.brand) •••• \(r.last4)" }
    }

    private func apply(_ r: LicenseScan.Result) {
        setField("Type", "Driver's license")
        setField("Number", r.number, secret: true)
        setField("Name", r.name)
        setField("Expires", r.expires)
        setField("Date of birth", r.birthDate)
        setField("Address", r.address)
        if item.title.isEmpty { item.title = "Driver's license" + (r.state.map { " (\($0))" } ?? "") }
    }

    private func defaultFields(_ k: ItemKind) -> [VaultItem.Field] {
        switch k {
        case .card: return [.init(label: "Name on card", value: ""), .init(label: "Number", value: "", secret: true),
                            .init(label: "Expires", value: ""), .init(label: "Security code", value: "", secret: true)]
        case .bank: return [.init(label: "Bank", value: ""), .init(label: "Routing number", value: "", secret: true),
                            .init(label: "Account number", value: "", secret: true)]
        case .identity: return [.init(label: "Type", value: ""), .init(label: "Number", value: "", secret: true),
                                .init(label: "Name", value: ""), .init(label: "Expires", value: "")]
        case .personal: return [.init(label: "Name", value: ""), .init(label: "Email", value: ""), .init(label: "Phone", value: ""),
                                .init(label: "Address", value: "")]
        default: return []
        }
    }

    private func save() {
        var it = item
        if it.kind == .login {
            it.setPassword(newPassword)
            it.urls = url.isEmpty ? [] : [url]
            if it.title.isEmpty { it.title = Domain.host(from: url).map(Domain.base) ?? url }
        }
        it.fields = it.formattedFields.filter { !$0.value.isEmpty }
        store.upsert(it)
        dismiss()
    }
}

/// Save in a sheet's toolbar: the prominent amber style where the system has it.
struct SaveButton: View {
    var title = "Save"
    let action: () -> Void
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) { Text(title).fontWeight(.semibold).foregroundStyle(Ink.bg) }
                .buttonStyle(.glassProminent).tint(Ink.amber)
        } else {
            Button(title, action: action).fontWeight(.semibold)
        }
    }
}

/// The detail screen shows its own title in the header row, so the bar title is left out.
private struct HideBarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.toolbar(removing: .title) } else { content }
    }
}

/// Editing sheets use the full page on the large inner screen instead of a small floating card.
struct PageSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.presentationSizing(.page) } else { content }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
