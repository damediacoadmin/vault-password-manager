import SwiftUI
import UniformTypeIdentifiers

struct MacRoot: View {
    @EnvironmentObject var store: VaultStore
    var body: some View {
        Group {
            switch store.state {
            case .empty: MacSetup()
            case .locked: MacUnlock()
            case .unlocked:
                if store.needsNewMaster { MacRecoveryReset() } else { MacMain() }
            }
        }
        .background(Ink.bg)
    }
}

// MARK: Main window

enum MacSection: Hashable { case kind(ItemKind), trash, health, claude, chrome, settings }

struct MacMain: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var section: MacSection
    @State private var selected: UUID?

    init(section: MacSection = .kind(.login), selected: UUID? = nil) {
        _section = State(initialValue: section)
        _selected = State(initialValue: selected)
    }
    @State private var query = ""
    @AppStorage("homeSort") private var sort: ItemSort = .name
    @State private var editing: VaultItem?
    @State private var isNew = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 210)
            Rectangle().fill(Ink.line).frame(width: 1)
            switch section {
            case .kind(let k):
                list(k).frame(width: 320)
                Rectangle().fill(Ink.line).frame(width: 1)
                MacDetail(id: selected) { editing = $0; isNew = false }.frame(maxWidth: .infinity)
            case .trash: MacTrash()
            case .health: MacHealth { selected = $0; section = .kind(.login) }
            case .claude: MacClaudeAccess()
            case .chrome: MacChromeAccess()
            case .settings: MacSettings()
            }
        }
        .overlay(alignment: .bottom) { MacUndoBar().frame(maxWidth: 520).animation(.easeOut(duration: 0.2), value: store.lastTrashed?.id) }
        .sheet(item: $editing) { item in MacEdit(item: item, isNew: isNew) { if let id = $0 { selected = id } } }
        .onAppear { inbox.fetchIfNeeded() }
        .onChange(of: inbox.token) { _, _ in inbox.fetchIfNeeded() }
        .alert("Transfer did not finish", isPresented: Binding(get: { inbox.error != nil }, set: { if !$0 { inbox.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(inbox.error ?? "") }
        .sheet(item: $inbox.result) { r in
            MacExchangeReview(result: r) { inbox.result = nil }
        }
    }
    @ObservedObject private var inbox = ExchangeInbox.shared
    @Environment(\.openWindow) private var openWindow

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 36)
            Eyebrow("Vault").padding(.horizontal, 16).padding(.bottom, 6)
            side(.kind(.login), "Logins", count(.login))
            side(.kind(.card), "Cards and banks", count(.card) + count(.bank))
            side(.kind(.identity), "IDs", count(.identity))
            side(.kind(.note), "Notes", count(.note))
            side(.kind(.personal), "Personal info", count(.personal))
            side(.trash, "Trash", store.trashedItems.isEmpty ? nil : store.trashedItems.count)
            Eyebrow("Safety").padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 6)
            side(.health, "Health", nil)
            side(.claude, "Claude access", nil)
            side(.chrome, "Browsers", nil)
            side(.settings, "Settings", nil)
            Button { openWindow(id: "generator") } label: {
                HStack { Text("Password generator").font(.plex(13)).foregroundStyle(Ink.text); Spacer(); Image(systemName: "arrow.up.forward.square").foregroundStyle(Ink.muted) }
                    .padding(.horizontal, 13).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open the password generator (Option-Command-G)")
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                SyncBadge(sync: sync)
                if sync.enabled {
                    ForEach(sync.otherDevices) { d in
                        Text("\(d.name) · \(d.lastSeen.formatted(.relative(presentation: .named)))").font(.mono(11)).foregroundStyle(Ink.muted).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture { section = .settings }
            // A click shortcut to Sync settings; the Settings button above is the keyboard way there.
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens sync settings")
            .accessibilityAction { section = .settings }
            Button { store.lock() } label: { Text("LOCK").font(.mono(12, .medium)).tracking(1).foregroundStyle(Ink.amber).frame(maxWidth: .infinity, minHeight: 36) }
                .buttonStyle(.plain).padding(12)
        }
        .background(Ink.bg)
    }

    private func count(_ k: ItemKind) -> Int { store.items.filter { $0.kind == k }.count }

    private func side(_ s: MacSection, _ title: String, _ n: Int?) -> some View {
        let on = section == s
        return Button { section = s; query = "" } label: {
            HStack {
                Text(LocalizedStringKey(title)).font(.plex(13)).foregroundStyle(on ? Ink.amber : Ink.text)
                Spacer()
                if let n { Text("\(n)").font(.mono(12)).foregroundStyle(Ink.muted) }
            }
            .padding(.horizontal, 13).frame(height: 30)
            .background(on ? Ink.panel : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(Ink.amber).frame(width: 3) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func list(_ k: ItemKind) -> some View {
        let items = store.items.filter { $0.kind == k || (k == .card && $0.kind == .bank) }
            .filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) || $0.username.localizedCaseInsensitiveContains(query) || $0.urls.joined().localizedCaseInsensitiveContains(query) }
        let sorted = sort == .name
            ? items.sorted { a, b in a.favorite != b.favorite ? a.favorite : ItemSort.byName(a, b) }
            : sort.sorted(items)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                MacSearch(text: $query)
                Menu {
                    Picker("Sort By", selection: $sort) { ForEach(ItemSort.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline)
                } label: { Image(systemName: "arrow.up.arrow.down").foregroundStyle(Ink.mid) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Sort by \(sort.title.lowercased())")
                .accessibilityLabel("Sort").accessibilityValue(sort.title)
                Button { editing = VaultItem(kind: k); isNew = true } label: {
                    Image(systemName: "plus").foregroundStyle(Ink.bg).frame(width: 36, height: 36).background(Ink.amber, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).help("New \(k.singular.lowercased())").accessibilityLabel("New \(k.singular.lowercased())")
            }
            .padding(.horizontal, 14).padding(.top, 36).padding(.bottom, 10)
            Hairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sorted) { it in
                        Button { selected = it.id } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 0) {
                                        Text(it.displayName).font(.plex(14, .medium)).foregroundStyle(Ink.text).lineLimit(1)
                                        if let h = it.hostHint { Text(" · \(h)").font(.mono(11)).foregroundStyle(Ink.muted).lineLimit(1) }
                                    }
                                    Text(it.kind == .login ? it.username : it.subtitle)
                                        .font(.plex(13)).foregroundStyle(Ink.mid).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                if !it.otp.isEmpty { Tag(text: "2FA") }
                                Button { store.toggleFavorite(it.id) } label: {
                                    Image(systemName: it.favorite ? "star.fill" : "star").font(.system(size: 12))
                                        .foregroundStyle(it.favorite ? Ink.amber : Ink.muted).frame(width: 24, height: 24).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless).help(it.favorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"))
                            }
                            .padding(.horizontal, 14).frame(height: 52)
                            .background(selected == it.id ? Ink.panelHi : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(it.favorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites")) { store.toggleFavorite(it.id) }
                        }
                        Hairline()
                    }
                    if items.isEmpty {
                        Text(store.items.isEmpty ? String(localized: "Nothing here yet. Use + or move everything from Dashlane in Settings.") : String(localized: "Nothing matches."))
                            .font(.plex(13)).foregroundStyle(Ink.mid).padding(16)
                    }
                }
            }
        }
        .background(Ink.bg)
    }
}

// MARK: Mac components

struct MacSearch: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(Ink.muted)).textFieldStyle(.plain).font(.plex(14)).foregroundStyle(Ink.text)
                .accessibilityLabel("Search")
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).controlBorder(6)
    }
}

/// A field you name yourself, with Hidden for private values.
struct MacCustomField: View {
    @Binding var field: VaultItem.Field
    var remove: () -> Void
    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            MacField(label: "Field name", text: $field.label).frame(width: 170)
            MacField(label: field.label.isEmpty ? "Value" : field.label, text: $field.value, secure: field.secret, mono: field.secret)
            Toggle("Hidden", isOn: $field.secret).toggleStyle(.checkbox).font(.plex(12)).foregroundStyle(Ink.mid).frame(height: 36)
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.plain).foregroundStyle(Ink.muted).frame(height: 36).help("Remove this field")
                .accessibilityLabel("Remove field \(field.label)")
        }
    }
}

struct MacField: View {
    let label: String
    @Binding var text: String
    var secure = false
    var mono = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(label)
            Group { if secure { SecureField("", text: $text) } else { TextField("", text: $text) } }
                .textFieldStyle(.plain).font(mono ? .mono(14) : .plex(14)).foregroundStyle(Ink.text)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).controlBorder(6)
                .accessibilityLabel(LocalizedStringKey(label))
        }
    }
}


struct MacExchangeReview: View {
    @EnvironmentObject var store: VaultStore
    let result: DashlaneImport.Result
    var done: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Move from \(result.files.first ?? "Dashlane")")
            Text("\(result.items.count) items ready to move").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
            Text("Read on this Mac only, straight from the other app through Apple's secure transfer. No file is saved.").font(.plex(14)).foregroundStyle(Ink.mid)
            Panel {
                VStack(spacing: 0) {
                    row("Logins", result.count(.login)); Hairline()
                    row("Passkeys", result.items.reduce(0) { $0 + ($1.passkeys?.count ?? 0) }); Hairline()
                    row("One-time codes, inside logins", result.otpCount); Hairline()
                    row("Secure notes", result.count(.note)); Hairline()
                    row("Cards and bank accounts", result.count(.card) + result.count(.bank)); Hairline()
                    row("IDs and personal info", result.count(.identity) + result.count(.personal))
                }
            }
            if !result.passkeySites.isEmpty {
                Text("\(result.passkeySites.count) passkeys could not move. Vault lists those sites so you can add a new passkey on each: \(result.passkeySites.joined(separator: ", ")).")
                    .font(.plex(13)).foregroundStyle(Ink.amber)
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 110)
                let plan = ImportPlan.make(result.items, existing: store.payload.items)
                Button(plan.total == 0 ? "Done" : plan.total == 1 ? "Move 1 Item" : "Move \(plan.total) Items") { store.apply(plan); done() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 180)
            }
        }
        .padding(28).frame(width: 620).background(Ink.bg)
    }
    private func row(_ k: String, _ n: Int) -> some View {
        HStack { Text(LocalizedStringKey(k)).font(.plex(14)).foregroundStyle(Ink.text); Spacer(); Text("\(n)").font(.mono(15, .medium)).foregroundStyle(Ink.text) }
            .padding(.horizontal, 16).frame(height: 42)
    }
}
