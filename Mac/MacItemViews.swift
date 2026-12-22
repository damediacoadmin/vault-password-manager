import SwiftUI
import UniformTypeIdentifiers

struct MacDetail: View {
    @EnvironmentObject var store: VaultStore
    let id: UUID?
    var edit: (VaultItem) -> Void
    @State private var reveal = false
    @State private var removingPasskey: Passkey?
    @State private var renamingPasskey: Passkey?
    @State private var passkeyName = ""

    var body: some View {
        if let id, let item = store.items.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displayName).font(.plex(30, .semibold)).foregroundStyle(Ink.text)
                            if let h = item.primaryHost { Text(h).font(.mono(13)).foregroundStyle(Ink.muted) }
                        }
                        Spacer()
                        Button { store.toggleFavorite(item.id) } label: {
                            Image(systemName: item.favorite ? "star.fill" : "star").foregroundStyle(Ink.amber).frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain).help(item.favorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"))
                        CapsButton("Edit") { edit(item) }
                    }
                    if let t = TOTP(item.otp) { MacCode(totp: t) }
                    Panel {
                        VStack(spacing: 0) {
                            let rows = fields(item)
                            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Eyebrow(r.0)
                                        Text(r.2 && !reveal ? String(repeating: "•", count: 14) : r.1).font(.mono(14)).foregroundStyle(Ink.text).textSelection(.enabled)
                                    }
                                    Spacer()
                                    if r.2 { CapsButton(reveal ? "Hide" : "Show", color: Ink.mid) { reveal.toggle() } }
                                    if r.0 == "Website", let url = VaultItem(urls: [r.1]).websiteURL {
                                        CapsButton("Open", color: Ink.mid) { store.markUsed(item.id); NSWorkspace.shared.open(url) }.help("Open \(url.host ?? "website") in your browser")
                                    }
                                    CapsButton("Copy") { Clipboard.copy(r.1); if r.0 == "Password" { store.markUsed(item.id) } }
                                }
                                .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
                                if i < rows.count - 1 { Hairline() }
                            }
                        }
                    }
                    if let keys = item.passkeys, !keys.isEmpty {
                        Panel {
                            VStack(spacing: 0) {
                                ForEach(Array(keys.enumerated()), id: \.element.id) { i, pk in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Eyebrow("Passkey")
                                            Text(pk.displayName).font(.mono(14)).foregroundStyle(Ink.text)
                                            Text([pk.label?.isEmpty == false ? pk.rpID : "", pk.userName, "created \(pk.created.formatted(date: .abbreviated, time: .omitted))"].filter { !$0.isEmpty }.joined(separator: " · "))
                                                .font(.plex(12)).foregroundStyle(Ink.muted)
                                        }
                                        Spacer()
                                        CapsButton("Rename", color: Ink.amber) { passkeyName = pk.label ?? ""; renamingPasskey = pk }
                                        CapsButton("Remove", color: Ink.red) { removingPasskey = pk }
                                    }
                                    .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
                                    if i < keys.count - 1 { Hairline() }
                                }
                            }
                        }
                        .confirmationDialog("Remove the passkey for \(removingPasskey?.rpID ?? "")?",
                                            isPresented: Binding(get: { removingPasskey != nil }, set: { if !$0 { removingPasskey = nil } })) {
                            Button("Remove Passkey", role: .destructive) { if let pk = removingPasskey { store.removePasskey(pk.credentialID, from: item.id) }; removingPasskey = nil }
                        } message: { Text("You will no longer be able to sign in with it. Remove it from your account on the website too.") }
                        .alert("Name this passkey", isPresented: Binding(get: { renamingPasskey != nil }, set: { if !$0 { renamingPasskey = nil } })) {
                            TextField("Name", text: $passkeyName)
                            Button("Save") { if let pk = renamingPasskey { store.renamePasskey(pk.credentialID, in: item.id, to: passkeyName) }; renamingPasskey = nil }
                            Button("Cancel", role: .cancel) { renamingPasskey = nil }
                        } message: { Text("A name helps when a site has more than one passkey. Leave it empty to show the website.") }
                    }
                    MacFilesPanel(item: item)
                    if !item.notes.isEmpty {
                        Panel { VStack(alignment: .leading, spacing: 6) { Eyebrow("Notes"); Text(item.notes).font(.plex(14)).foregroundStyle(Ink.text).textSelection(.enabled) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                    }
                    // The per-login Claude switch only means something once Claude access is on.
                    if item.kind.aiEligible && store.payload.aiEnabled {
                        Panel {
                            InkToggle(isOn: Binding(get: { item.aiAllowed }, set: { v in var it = item; it.aiAllowed = v; store.upsert(it) }),
                                      label: "Claude may use this login", detail: "Touch ID on this Mac, every time")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                    }
                }
                .padding(24)
            }
            .onChange(of: id) { _, _ in reveal = false }
        } else {
            VStack { Eyebrow("Select an item") }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func fields(_ it: VaultItem) -> [(String, String, Bool)] {
        var rows: [(String, String, Bool)] = []
        if !it.username.isEmpty { rows.append((String(localized: "Username"), it.username, false)) }
        if !it.password.isEmpty { rows.append((String(localized: "Password"), it.password, true)) }
        for u in it.urls { rows.append((String(localized: "Website"), u, false)) }
        for f in it.formattedFields where !f.value.isEmpty { rows.append((f.displayLabel, f.value, f.secret)) }
        return rows
    }
}

struct MacCode: View {
    let totp: TOTP
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let code = totp.code(at: ctx.date), left = totp.secondsLeft(at: ctx.date)
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Eyebrow("One-time code"); Spacer(); Eyebrow("\(left) s") }
                    HStack(alignment: .firstTextBaseline) {
                        Text(TOTP.pretty(code)).font(.mono(36, .medium)).tracking(4).foregroundStyle(Ink.amber)
                        Spacer()
                        CapsButton("Copy") { Clipboard.copy(code) }
                    }
                    CodeTicks(left: left, period: totp.period)
                }
                .padding(16)
            }
        }
    }
}

struct MacEdit: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State var item: VaultItem
    let isNew: Bool
    var saved: (UUID?) -> Void
    @State private var password = ""
    @State private var websites: [EditableURL] = []
    @State private var apps: [String] = []
    @State private var genOptions = PasswordGenerator.saved
    @State private var showGen = false
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    private let original: VaultItem

    init(item: VaultItem, isNew: Bool, saved: @escaping (UUID?) -> Void) {
        _item = State(initialValue: item); self.isNew = isNew; self.saved = saved
        original = item
        _password = State(initialValue: item.password)
        _websites = State(initialValue: EditableURL.rows(for: item))
        _apps = State(initialValue: item.appURLs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(isNew ? "New \(item.kind.singular)" : "Edit")
            MacField(label: "Title", text: $item.title)
            if item.kind == .login {
                MacField(label: "Username or email", text: $item.username, mono: true)
                UsernameChips(username: $item.username)
                HStack(alignment: .bottom) {
                    MacField(label: "Password", text: $password, mono: true)
                    CapsButton("New") { password = PasswordGenerator.make(genOptions); showGen = true }
                }
                if showGen {
                    GeneratorControls(options: $genOptions).onChange(of: genOptions) { _, o in password = PasswordGenerator.make(o) }
                }
                ForEach($websites) { $site in
                    HStack(alignment: .bottom) {
                        MacField(label: site.id == websites.first?.id ? "Website" : String(localized: "Other website"), text: $site.text, mono: true)
                        if websites.count > 1 {
                            Button { websites.removeAll { $0.id == site.id } } label: { Image(systemName: "minus.circle").frame(width: 28, height: 36) }
                                .buttonStyle(.plain).foregroundStyle(Ink.muted).help("Remove this website")
                                .accessibilityLabel("Remove website \(site.text)")
                        }
                    }
                }
                Button("Add another website") { websites.append(EditableURL(text: "")) }.buttonStyle(.plain).foregroundStyle(Ink.amber)
                ForEach(apps, id: \.self) { app in
                    HStack {
                        Eyebrow("App")
                        Text(app.dropFirst(4)).font(.mono(13)).foregroundStyle(Ink.text)
                        Spacer()
                        Button { apps.removeAll { $0 == app } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).foregroundStyle(Ink.muted).help("Remove this app link")
                            .accessibilityLabel("Remove app link \(app.dropFirst(4))")
                    }
                }
                MacField(label: "2FA setup key", text: $item.otp, mono: true)
            }
            let builtIn = item.kind.builtInLabels
            ForEach($item.fields) { $f in
                if builtIn.contains(f.label) {
                    MacField(label: f.displayLabel, text: $f.value, mono: f.secret)
                } else {
                    MacCustomField(field: $f) { item.fields.removeAll { $0.id == f.id } }
                }
            }
            Button(item.kind == .login || item.kind == .note ? String(localized: "Add custom field") : String(localized: "Add field")) { item.fields.append(.init(label: "", value: "")) }
                .buttonStyle(.plain).foregroundStyle(Ink.amber)
            MacField(label: "Notes", text: $item.notes)
            HStack(spacing: 12) {
                MacField(label: "Collection", text: $item.collection)
                MacField(label: "Tags, separated by commas", text: Binding(get: { (item.tags ?? []).joined(separator: ", ") },
                                                                            set: { item.tags = VaultItem.tags(from: $0) }))
            }
            HStack {
                if !isNew { Button("Move to Trash") { confirmDelete = true }.buttonStyle(InkButtonStyle(kind: .destructive, height: 36)).frame(width: 140) }
                Spacer()
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }
                    .buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 100).keyboardShortcut(.defaultAction)
                    .disabled(!draft.hasContent)
            }
            .padding(.top, 8)
        }
        .padding(24).frame(width: 460).background(Ink.bg)
        .confirmationDialog("Move \(item.displayName.isEmpty ? "this item" : item.displayName) to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { store.delete(item.id); saved(nil); dismiss() }
        } message: { Text("You can restore it from the Trash for 30 days.") }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .onAppear {
            if item.fields.isEmpty { item.fields = item.kind.defaultFields }
        }
    }

    private var draft: VaultItem { VaultItem.editDraft(item, password: password, websites: websites.map(\.text), apps: apps) }
    private var hasChanges: Bool { draft != VaultItem.editDraft(original) }

    private func save() {
        guard draft.hasContent else { return }
        let it = VaultItem.finishedEdit(item, password: password, websites: websites.map(\.text), apps: apps)
        store.upsert(it); saved(it.id); dismiss()
    }
}
