import SwiftUI

// MARK: - Item detail

struct ItemDetailView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let id: UUID
    /// Called when the item is deleted, for the two-pane layout. Otherwise the view pops itself.
    var onGone: (() -> Void)? = nil
    /// Two-pane layout: keep Favourite and Edit along the pane's top edge, since the side bar holds the tabs.
    var keepTopBar = false
    @State private var reveal = false
    @State private var editing = false
    @State private var showHistory = false
    @State private var copied: String?
    @State private var removingPasskey: Passkey?
    @State private var renamingPasskey: Passkey?
    @State private var passkeyName = ""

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
            Label(item.favorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"), systemImage: item.favorite ? "star.fill" : "star")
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
                        Text(([item.kind.singular] + item.labels).joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0))
            }
            if let totp = TOTP(item.otp) {
                Section { CodeRow(totp: totp) { copied = "code" + UUID().uuidString }.listRowBackground(Ink.row) }
            }
            fieldsSection(item)
            if let keys = item.passkeys, !keys.isEmpty { passkeySection(item, keys) }
            if item.kind == .login && !item.password.isEmpty { securitySection(item) }
            if !item.notes.isEmpty {
                Section("Notes") {
                    Text(item.notes).font(.body).foregroundStyle(Ink.text).textSelection(.enabled)
                        .listRowBackground(Ink.row)
                }
            }
            FilesSection(item: item)
            // Shown only once AI access is turned on (in Vault on the Mac; the setting syncs here).
            if item.kind.aiEligible && store.payload.aiEnabled {
                Section {
                    InkToggle(isOn: Binding(get: { item.aiAllowed }, set: { v in var it = item; it.aiAllowed = v; store.upsert(it) }),
                              label: "Claude may use this login")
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
        .confirmationDialog("Remove the passkey for \(removingPasskey?.rpID ?? "")?", isPresented: Binding(get: { removingPasskey != nil }, set: { if !$0 { removingPasskey = nil } }),
                            titleVisibility: .visible) {
            Button("Remove Passkey", role: .destructive) { if let pk = removingPasskey { store.removePasskey(pk.credentialID, from: item.id) }; removingPasskey = nil }
        } message: {
            Text("You will no longer be able to sign in with it. Remove it from your account on the website too.")
        }
        .alert("Name This Passkey", isPresented: Binding(get: { renamingPasskey != nil }, set: { if !$0 { renamingPasskey = nil } })) {
            TextField("Name", text: $passkeyName)
            Button("Save") { if let pk = renamingPasskey { store.renamePasskey(pk.credentialID, in: item.id, to: passkeyName) }; renamingPasskey = nil }
            Button("Cancel", role: .cancel) { renamingPasskey = nil }
        } message: {
            Text("A name helps when a site has more than one passkey. Leave it empty to show the website.")
        }
        .sheet(isPresented: $editing) { NavigationStack { ItemEditView(item: item, isNew: false) }.modifier(PageSheet()) }
        .sheet(isPresented: $showHistory) { NavigationStack { HistoryView(item: item) } }
    }

    private func fieldsSection(_ item: VaultItem) -> some View {
        var rows: [(String, String, Bool)] = []
        if !item.username.isEmpty { rows.append((String(localized: "Username"), item.username, false)) }
        if !item.password.isEmpty { rows.append((String(localized: "Password"), item.password, true)) }
        for u in item.urls { rows.append((String(localized: "Website"), u, false)) }
        for f in item.formattedFields where !f.value.isEmpty { rows.append((f.displayLabel, f.value, f.secret)) }
        return Section {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.0).font(.footnote).foregroundStyle(Ink.muted).accessibilityHidden(true)
                        Text(r.2 && !reveal ? String(repeating: "•", count: 12) : r.1)
                            .font(r.2 && reveal ? .mono(17, relativeTo: .body) : r.2 ? .system(size: 17, weight: .black) : .body).tracking(r.2 && !reveal ? 1 : 0)
                            .foregroundStyle(Ink.text)
                            .textSelection(.enabled)
                            .accessibilityLabel("\(r.0), " + (r.2 && !reveal ? "hidden" : r.1))
                    }
                    Spacer(minLength: 8)
                    if r.2 {
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash" : "eye").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                        .accessibilityLabel(reveal ? "Hide \(r.0.lowercased())" : "Show \(r.0.lowercased())")
                    }
                    if r.0 == "Website", let url = VaultItem(urls: [r.1]).websiteURL {
                        Button { store.markUsed(item.id); openURL(url) } label: {
                            Image(systemName: "arrow.up.forward.square").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                        .accessibilityLabel("Open website")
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

    private func passkeySection(_ item: VaultItem, _ keys: [Passkey]) -> some View {
        Section("Passkeys") {
            ForEach(keys) { pk in
                HStack(spacing: 12) {
                    Image(systemName: "person.badge.key").foregroundStyle(Ink.amber).frame(width: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pk.displayName).foregroundStyle(Ink.text)
                        Text([pk.label?.isEmpty == false ? pk.rpID : "", pk.userName, "Created \(pk.created.formatted(date: .abbreviated, time: .omitted))"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Ink.mid)
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Button("Rename", systemImage: "pencil") { passkeyName = pk.label ?? ""; renamingPasskey = pk }
                        Button("Remove", systemImage: "trash", role: .destructive) { removingPasskey = pk }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Ink.amber)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Passkey options")
                }
                .listRowBackground(Ink.row)
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: "Rename passkey") { passkeyName = pk.label ?? ""; renamingPasskey = pk }
                .accessibilityAction(named: "Remove passkey") { removingPasskey = pk }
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
                Text(LocalizedStringKey(s.rawValue.capitalized)).foregroundStyle(s == .weak ? Ink.amber : Ink.text)
                Spacer()
                Text("\(bits) BITS").font(.mono(13, .medium, relativeTo: .footnote)).tracking(1).foregroundStyle(Ink.mid)
            }
            .listRowBackground(Ink.row)
            .accessibilityElement(children: .combine)
            fact(uses > 1 ? "exclamationmark.triangle" : "checkmark.circle", uses > 1,
                 uses > 1 ? "Reused" : "Unique", uses > 1 ? "On \(uses) sites" : String(localized: "Only here"))
            fact(old ? "clock.badge.exclamationmark" : "clock", old,
                 old ? String(localized: "Older than 2 years") : String(localized: "Changed"), item.passwordChanged.formatted(.relative(presentation: .named)).capitalizedFirst)
        }
    }

    private func fact(_ symbol: String, _ warn: Bool, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(warn ? Ink.amber : Ink.muted).frame(width: 22)
            Text(LocalizedStringKey(title)).foregroundStyle(warn ? Ink.amber : Ink.text)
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
                        .accessibilityLabel(reveal.contains(i) ? String(localized: "Hide password") : String(localized: "Show password"))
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
