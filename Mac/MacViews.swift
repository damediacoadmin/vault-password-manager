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

// MARK: Lock screens

struct MacUnlock: View {
    @EnvironmentObject var store: VaultStore
    @State private var askedThisVisit = false
    static var launched = false
    @State private var master = ""
    @State private var error: String?
    @State private var opening = false
    @State private var recovering = false
    @FocusState private var focus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Eyebrow("Vault"); Spacer(); Eyebrow(opening ? "Opening" : "Locked") }
            Spacer()
            DialMark().frame(width: 96, height: 96).padding(.bottom, 28)
            Text("Locked.").font(.plex(40, .semibold)).foregroundStyle(Ink.text)
            Text("Logins, passkeys, cards and notes, sealed on this Mac.").font(.plex(16)).foregroundStyle(Ink.mid).padding(.top, 8)
            if let error { Text(error).font(.plex(14)).foregroundStyle(Ink.red).padding(.top, 12) }
            Spacer()
            if store.hasBiometrics {
                Button { bio() } label: {
                    HStack { Text("Unlock with \(VaultCrypto.biometryName())"); Spacer(); Image(systemName: "touchid").font(.system(size: 20)) }.padding(.horizontal, 16)
                }
                .buttonStyle(InkButtonStyle(kind: .accentOutline, height: 52))
                .padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                SecureField("", text: $master, prompt: Text("Master password").foregroundStyle(Ink.muted))
                    .textFieldStyle(.plain).font(.plex(15)).foregroundStyle(Ink.text).focused($focus)
                    .padding(.horizontal, 14).frame(height: 44)
                    .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).controlBorder(6)
                    .onSubmit(unlock)
                    .disabled(opening)
                Button(opening ? "Opening" : "Unlock", action: unlock).buttonStyle(InkButtonStyle(kind: .primary, height: 44)).frame(width: 110).disabled(master.isEmpty || opening)
            }
            Button("Forgot master password?") { recovering = true }
                .buttonStyle(.plain).font(.plex(13)).foregroundStyle(Ink.amber).padding(.top, 10)
            Hairline().padding(.top, 24)
            HStack { Eyebrow("AES-256"); Spacer(); Eyebrow("Secure Enclave"); Spacer(); Eyebrow("Locks on sleep") }.padding(.top, 10)
        }
        .padding(32)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            focus = !store.hasBiometrics
            // Only at launch. Locks that happen while you work (Lock button, a finished Claude or
            // Chrome request) don't pop up Touch ID on their own.
            if !MacUnlock.launched { MacUnlock.launched = true; autoBio() }
        }
        // Coming back to Vault while it's locked asks for Touch ID straight away, one prompt per visit.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in autoBio() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in askedThisVisit = false }
        .sheet(isPresented: $recovering) { MacRecoveryUnlock() }
    }

    /// Asks for Touch ID on its own when Vault is in front, so unlocking is one step.
    private func autoBio() {
        guard !askedThisVisit, NSApp.isActive, store.state == .locked, store.hasBiometrics, VaultCrypto.biometryAvailable else { return }
        askedThisVisit = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard store.state == .locked, NSApp.isActive else { return }
            bio()
        }
    }

    private func unlock() {
        guard !master.isEmpty, !opening else { return }
        let pw = master; master = ""
        opening = true; error = nil
        Task {
            do { try await store.unlockAsync(master: pw) } catch { self.error = error.localizedDescription }
            opening = false
        }
    }
    private func bio() {
        do { try store.unlockWithBiometrics(); error = nil } catch VaultError.cancelled {} catch { self.error = error.localizedDescription }
    }
}

/// "Forgot master password?": unlock with the recovery code, then a new master password is required.
struct MacRecoveryUnlock: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State private var code = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Forgot master password")
            Text("Unlock with your recovery code").font(.plex(22, .semibold)).foregroundStyle(Ink.text)
            Text("Enter the code from your Recovery Kit. Next you will set a new master password and get a new recovery code.")
                .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            MacField(label: "Recovery code", text: $code, mono: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100).keyboardShortcut(.cancelAction)
                Button("Unlock") {
                    do { try store.unlock(recoveryCode: code); code = ""; dismiss() }
                    catch { self.error = error.localizedDescription; code = "" }
                }
                .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 100).keyboardShortcut(.defaultAction).disabled(code.isEmpty)
            }
            .padding(.top, 6)
        }
        .padding(24).frame(width: 460).background(Ink.bg)
    }
}

/// Required after a recovery-code unlock: a new master password, then a new recovery code, before the vault opens.
struct MacRecoveryReset: View {
    @EnvironmentObject var store: VaultStore
    @State private var master = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var error: String?
    @State private var code: String?
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let code {
                HStack { Eyebrow("Recovery kit"); Spacer(); Eyebrow("Step 2 of 2") }
                Text("Write down your new code.").font(.plex(32, .semibold)).foregroundStyle(Ink.text)
                Text("Your old recovery code no longer opens this vault. Keep this one on paper. Vault shows it once.")
                    .font(.plex(15)).foregroundStyle(Ink.mid)
                Text(code).font(.mono(22, .medium)).tracking(3).foregroundStyle(Ink.amber).textSelection(.enabled)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.amberFill, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.amber))
                InkToggle(isOn: $saved, label: "I wrote it down")
                Button("Open My Vault") { store.finishRecovery() }.buttonStyle(InkButtonStyle(kind: .primary)).disabled(!saved).opacity(saved ? 1 : 0.5)
            } else {
                HStack { Eyebrow("Vault"); Spacer(); Eyebrow("Step 1 of 2") }
                Text("Set a new master password.").font(.plex(32, .semibold)).foregroundStyle(Ink.text)
                Text("You opened your vault with the recovery code. Choose a new master password to finish. At least 12 characters; five random words works well.")
                    .font(.plex(15)).foregroundStyle(Ink.mid)
                MacField(label: "New master password", text: $master, secure: true)
                MacField(label: "Type it again", text: $confirm, secure: true)
                if !confirm.isEmpty && master != confirm { Eyebrow("The two passwords don't match yet") }
                if let error { Text(error).font(.plex(14)).foregroundStyle(Ink.red) }
                HStack {
                    Button("Lock Vault") { store.lock() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 44)).frame(width: 140).disabled(working)
                    Spacer()
                    Button(working ? "Stretching" : "Continue", action: save).buttonStyle(InkButtonStyle(kind: .primary, height: 44)).frame(width: 160)
                        .disabled(master.count < 12 || master != confirm || working)
                }
            }
        }
        .padding(32).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func save() {
        let pw = master
        working = true; error = nil
        Task {
            do { code = try await store.resetMasterAfterRecovery(new: pw); master = ""; confirm = "" }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

/// Settings: change the master password (needs the current one).
struct MacChangeMaster: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Change master password")
            MacField(label: "Current master password", text: $current, secure: true)
            MacField(label: "New master password", text: $new, secure: true)
            MacField(label: "Type it again", text: $confirm, secure: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            else if !confirm.isEmpty && new != confirm { Text("The two new passwords don't match yet.").font(.plex(12)).foregroundStyle(Ink.muted) }
            else { Text("At least 12 characters. Five random words works well. Chrome linked to this vault will then ask you to scan its QR code once instead of taking the old password.").font(.plex(12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100).keyboardShortcut(.cancelAction)
                Button(working ? "Saving" : "Save") {
                    working = true; error = nil
                    Task {
                        do { try await store.changeMasterAsync(current: current, new: new); dismiss() }
                        catch { self.error = error.localizedDescription }
                        working = false
                    }
                }
                .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 100).keyboardShortcut(.defaultAction)
                .disabled(current.isEmpty || new.count < 12 || new != confirm || working)
            }
            .padding(.top, 6)
        }
        .padding(24).frame(width: 460).background(Ink.bg)
    }
}

struct MacSetup: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var master = ""
    @State private var confirm = ""
    @State private var useBio = true
    @State private var code: String?
    @State private var error: String?
    @State private var saved = false
    @State private var joining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let code {
                Eyebrow("Recovery kit")
                Text("Write this down.").font(.plex(32, .semibold)).foregroundStyle(Ink.text)
                Text("If you forget your master password, this code is the only way back in. Keep it on paper. Vault shows it once.")
                    .font(.plex(15)).foregroundStyle(Ink.mid)
                Text(code).font(.mono(22, .medium)).tracking(3).foregroundStyle(Ink.amber).textSelection(.enabled)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.amberFill, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.amber))
                InkToggle(isOn: $saved, label: "I wrote it down")
                Button("Open My Vault") { store.finishSetup() }.buttonStyle(InkButtonStyle(kind: .primary)).disabled(!saved).opacity(saved ? 1 : 0.5)
            } else {
                HStack { Eyebrow("Vault · new"); Spacer(); Eyebrow("Open source · MIT") }
                DialMark().frame(width: 72, height: 72).padding(.vertical, 8)
                Text("Every password.\nOne combination.").font(.plex(32, .semibold)).foregroundStyle(Ink.text)
                Text("Set a master password only you know. Four or five random words is strong and easy to type. Nobody can reset it, not even Vault.")
                    .font(.plex(15)).foregroundStyle(Ink.mid)
                MacField(label: "Master password", text: $master, secure: true)
                MacField(label: "Type it again", text: $confirm, secure: true)
                if !master.isEmpty { Eyebrow("\(PasswordGenerator.strength(master).rawValue) · \(Int(PasswordGenerator.entropy(master))) bits · 12 characters minimum") }
                if VaultCrypto.biometryAvailable { InkToggle(isOn: $useBio, label: "Unlock with Touch ID") }
                if let error { Text(error).font(.plex(14)).foregroundStyle(Ink.red) }
                Button("Create Vault") {
                    do { code = try store.create(master: master, useBiometrics: useBio); master = ""; confirm = "" }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(InkButtonStyle(kind: .primary)).disabled(master.count < 12 || master != confirm)
                Button("Already use Vault on your iPhone? Link this Mac") { joining = true }.buttonStyle(.plain).font(.plex(14)).foregroundStyle(Ink.amber)
                MacRestoreOnSetup()
            }
        }
        .padding(32).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $joining) { MacLinkView(sync: sync) { joining = false } }
    }
}

// MARK: Main window

enum MacSection: Hashable { case kind(ItemKind), trash, health, claude, chrome, settings }

struct MacMain: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var section: MacSection = .kind(.login)
    @State private var selected: UUID?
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
            side(.chrome, "Chrome", nil)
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
            .onTapGesture { section = .settings }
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
                Text(title).font(.plex(13)).foregroundStyle(on ? Ink.amber : Ink.text)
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
                Button { editing = VaultItem(kind: k); isNew = true } label: {
                    Image(systemName: "plus").foregroundStyle(Ink.bg).frame(width: 36, height: 36).background(Ink.amber, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).help("New \(k.singular.lowercased())")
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
                                .buttonStyle(.borderless).help(it.favorite ? "Remove from Favorites" : "Add to Favorites")
                            }
                            .padding(.horizontal, 14).frame(height: 52)
                            .background(selected == it.id ? Ink.panelHi : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(it.favorite ? "Remove from Favorites" : "Add to Favorites") { store.toggleFavorite(it.id) }
                        }
                        Hairline()
                    }
                    if items.isEmpty {
                        Text(store.items.isEmpty ? "Nothing here yet. Use + or move everything from Dashlane in Settings." : "Nothing matches.")
                            .font(.plex(13)).foregroundStyle(Ink.mid).padding(16)
                    }
                }
            }
        }
        .background(Ink.bg)
    }
}

struct MacDetail: View {
    @EnvironmentObject var store: VaultStore
    let id: UUID?
    var edit: (VaultItem) -> Void
    @State private var reveal = false
    @State private var removingPasskey: Passkey?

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
                        .buttonStyle(.plain).help(item.favorite ? "Remove from Favorites" : "Add to Favorites")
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
                                            Text(pk.rpID).font(.mono(14)).foregroundStyle(Ink.text)
                                            Text([pk.userName, "created \(pk.created.formatted(date: .abbreviated, time: .omitted))"].filter { !$0.isEmpty }.joined(separator: " · "))
                                                .font(.plex(12)).foregroundStyle(Ink.muted)
                                        }
                                        Spacer()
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
                    }
                    if !item.notes.isEmpty {
                        Panel { VStack(alignment: .leading, spacing: 6) { Eyebrow("Notes"); Text(item.notes).font(.plex(14)).foregroundStyle(Ink.text).textSelection(.enabled) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                    }
                    if item.kind.aiEligible {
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
        if !it.username.isEmpty { rows.append(("Username", it.username, false)) }
        if !it.password.isEmpty { rows.append(("Password", it.password, true)) }
        for u in it.urls { rows.append(("Website", u, false)) }
        for f in it.formattedFields where !f.value.isEmpty { rows.append((f.label.isEmpty ? "Field" : f.label, f.value, f.secret)) }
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
                        MacField(label: site.id == websites.first?.id ? "Website" : "Other website", text: $site.text, mono: true)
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
                    MacField(label: f.label, text: $f.value, mono: f.secret)
                } else {
                    MacCustomField(field: $f) { item.fields.removeAll { $0.id == f.id } }
                }
            }
            Button(item.kind == .login || item.kind == .note ? "Add custom field" : "Add field") { item.fields.append(.init(label: "", value: "")) }
                .buttonStyle(.plain).foregroundStyle(Ink.amber)
            MacField(label: "Notes", text: $item.notes)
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
        var it = item
        if it.kind == .login {
            it.setPassword(password)
            it.urls = VaultItem.combinedURLs(websites: websites.map(\.text), apps: apps)
            let first = it.websiteURLs.first ?? ""
            if it.title.isEmpty { it.title = Domain.host(from: first).map(Domain.base) ?? first }
        }
        it.fields = it.formattedFields.filter { !$0.value.isEmpty }
        store.upsert(it); saved(it.id); dismiss()
    }
}

// MARK: Health, Claude access, Settings

struct MacHealth: View {
    @EnvironmentObject var store: VaultStore
    var open: (UUID) -> Void
    @State private var breached: Set<UUID> = []
    @State private var checking = false
    @State private var checkedAt: Date?
    @State private var failure: String?
    @State private var breachChoice = BreachSettings.choice

    var body: some View {
        let r = HealthReport.build(store.items, breachedIDs: breached)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Eyebrow("Health"); Spacer()
                    if checking { Eyebrow("Checking breaches...") }
                    else if breachChoice != nil { CapsButton("Check breaches") { turnOnAndCheck() }.disabled(store.items.isEmpty) }
                }
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    Text("\(r.score)").font(.mono(80, .medium)).tracking(-3).foregroundStyle(Ink.text)
                    Text(r.toFix > 0 ? "out of 100. Fix \(r.toFix) to reach 100."
                         : checkedAt == nil ? "out of 100. No weak or reused logins. Not checked for breaches yet." : "out of 100. Nothing to fix.")
                        .font(.plex(15)).foregroundStyle(Ink.mid)
                }
                .padding(.top, 16)
                ScoreBar(total: r.total, bad: r.toFix).padding(.top, 12)
                if breachChoice == nil { breachOptIn.padding(.top, 20) }
                if let failure {
                    Text(failure).font(.plex(13)).foregroundStyle(Ink.amber).padding(.top, 12)
                } else if let checkedAt {
                    Text("Breaches last checked at \(checkedAt.formatted(date: .omitted, time: .shortened)).").font(.plex(13)).foregroundStyle(Ink.muted).padding(.top, 12)
                }
                group("Found in a breach", r.breached)
                group("Reused", r.reused.flatMap { $0 })
                group("Weak", r.weak)
                group("Older than 2 years", r.old)
            }
            .padding(32)
        }
        .frame(maxWidth: .infinity)
        .task { if breachChoice == true { await check() } }
    }

    private func check() async {
        guard !checking else { return }
        checking = true; failure = nil
        do { breached = try await BreachCheck.breachedIDs(store.items); checkedAt = Date() }
        catch { failure = BreachCheck.Failure().localizedDescription }
        checking = false
    }

    private func turnOnAndCheck() {
        BreachSettings.choice = true; breachChoice = true
        Task { await check() }
    }

    /// Shown once, before anything is sent: what a breach check does and a choice to turn it on.
    private var breachOptIn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Check for breached passwords?").font(.plex(15, .medium)).foregroundStyle(Ink.text)
            Text("Vault can look up your passwords in the Have I Been Pwned list of leaked passwords. Only the first 5 characters of a scrambled fingerprint of each password leave your Mac, never the password. Nothing is checked until you turn this on.")
                .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Turn on breach checks") { turnOnAndCheck() }.buttonStyle(InkButtonStyle(kind: .primary, height: 32)).frame(width: 200)
                Button("Not now") { BreachSettings.choice = false; breachChoice = false }.buttonStyle(InkButtonStyle(kind: .secondary, height: 32)).frame(width: 110)
            }
        }
        .padding(16).background(Ink.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Ink.line))
    }

    private func group(_ title: String, _ items: [VaultItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Eyebrow(title); Spacer(); Text("\(items.count)").font(.mono(14, .medium)).foregroundStyle(items.isEmpty ? Ink.muted : Ink.amber) }
                .padding(.top, 24).padding(.bottom, 8)
            Hairline()
            ForEach(items) { it in
                Button { open(it.id) } label: {
                    HStack { Text(it.title).font(.plex(14)).foregroundStyle(Ink.text); Spacer(); Text(it.primaryHost ?? "").font(.mono(12)).foregroundStyle(Ink.muted) }
                        .frame(height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Hairline()
            }
        }
    }
}

/// Same 50-cell bar as the iPhone.
struct ScoreBar: View {
    let total: Int
    let bad: Int
    var body: some View {
        let n = 50
        let badCells = total == 0 ? 0 : max(bad > 0 ? 1 : 0, Int((Double(bad) / Double(total) * Double(n)).rounded()))
        HStack(spacing: 2) { ForEach(0..<n, id: \.self) { i in Rectangle().fill(i >= n - badCells ? Ink.amber : Ink.text).frame(height: 12) } }
    }
}

struct MacClaudeAccess: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var ai: AIBroker
    @State private var connected = MCPSetup.isInstalled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Claude access").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                    Spacer()
                    Eyebrow("\(ai.requestsThisHour) of \(AIBroker.hourlyLimit) requests this hour")
                }
                Text("Off unless you turn it on. When it is on, Claude can ask Vault to fill one login into the open Chrome tab for that website. Claude never sees the password. Every request needs your click and Touch ID, and every request is listed below. Cards, IDs and notes are never shared.")
                    .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                if ai.onByOldDefault && ai.enabled {
                    Text("This was turned on by an older version of Vault. Turn it off if you do not use Claude with Vault.")
                        .font(.plex(13)).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                }
                Panel {
                    VStack(spacing: 0) {
                        InkToggle(isOn: Binding(get: { ai.enabled }, set: { ai.setEnabled($0) }), label: "Allow Claude to fill logins",
                                  detail: "Vault fills the login in Chrome. Claude only hears whether it worked.")
                            .padding(.horizontal, 16).padding(.vertical, 10)
                        if ai.enabled {
                            Hairline()
                            InkToggle(isOn: Binding(get: { ai.revealEnabled }, set: { ai.setRevealEnabled($0) }), label: "Let AI read passwords as text",
                                      detail: "Not recommended. Claude gets the password itself. Touch ID every time, no time window.")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                    }
                }
                Panel {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(connected ? "Connected to Claude Code" : "Not connected yet").font(.plex(14, .medium)).foregroundStyle(Ink.text)
                            Text("Adds Vault's fill_login tool to Claude Code on this Mac.").font(.plex(12)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        CapsButton(connected ? "Reconnect" : "Connect") { connected = MCPSetup.install() }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
                ForEach(ai.activeGrants, id: \.host) { g in
                    HStack {
                        Text("\(g.host.uppercased())").font(.mono(13)) + Text(" open for \(g.minutesLeft) more minutes").font(.plex(13))
                        Spacer()
                        CapsButton("Revoke") { ai.revoke(g.host) }
                    }
                    .foregroundStyle(Ink.amber).padding(.leading, 14)
                    .background(Ink.amberFill, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.amberLine))
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow { Eyebrow("Time"); Eyebrow("Site"); Eyebrow("From"); Eyebrow("Result") }.padding(.vertical, 8)
                    ForEach(store.payload.aiLog.prefix(100)) { e in
                        Divider().overlay(Ink.line).gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.mono(12))
                            Text(e.site).font(.mono(12))
                            Text(e.client).font(.plex(12))
                            Text(e.resultText).font(.plex(12))
                                .foregroundStyle(e.result == .denied || e.result == .blocked || e.result == .rateLimited ? Ink.red : e.result == .allowedWindow ? Ink.amber : Ink.text)
                        }
                        .foregroundStyle(Ink.text).padding(.vertical, 9)
                    }
                }
                if store.payload.aiLog.isEmpty { Text("No requests yet.").font(.plex(13)).foregroundStyle(Ink.muted) }
            }
            .padding(32)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MacSettings: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var importing = false
    @State private var result: DashlaneImport.Result?
    @State private var error: String?
    @State private var bio = false
    @State private var lockAfter = MacLock.seconds
    @State private var changingMaster = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Settings").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                SyncPanel(sync: sync).padding(.top, 8)
                QuickUsernamesPanel().padding(.top, 8)
                TransferTrace()
                Eyebrow("Backup and export").padding(.top, 8)
                MacBackupPanel()
                Eyebrow("Import passwords").padding(.top, 8)
                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Choose an export from Dashlane, 1Password, Bitwarden (CSV or unencrypted JSON), LastPass, Chrome or Apple Passwords, or a text file with Google Authenticator transfer links. It is read in memory on this Mac and never copied.")
                            .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                        Button("Choose export file") { importing = true }.buttonStyle(InkButtonStyle(kind: .accentOutline, height: 40)).frame(width: 240)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let result {
                    let plan = ImportPlan.make(result.items, existing: store.payload.items)
                    Panel {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(plan.total == 0 ? "Everything is already in Vault" : "\(plan.total) items ready to move\(result.source.map { " from \($0)" } ?? "")")
                                .font(.plex(18, .semibold)).foregroundStyle(Ink.text)
                            Text("New \(plan.new.count) · updated \(plan.updated.count) · already in Vault \(plan.skipped)\(result.skipped > 0 ? " · empty rows \(result.skipped)" : "")")
                                .font(.mono(12)).foregroundStyle(Ink.mid)
                            Text("Logins \(result.count(.login)) · one-time codes \(result.otpCount) · notes \(result.count(.note)) · cards and banks \(result.count(.card) + result.count(.bank)) · IDs and personal \(result.count(.identity) + result.count(.personal))")
                                .font(.mono(12)).foregroundStyle(Ink.muted)
                            if plan.differentPassword > 0 {
                                Text("\(plan.differentPassword) logins have a different password from the one in Vault. Both are kept.")
                                    .font(.plex(12)).foregroundStyle(Ink.mid)
                            }
                            HStack {
                                Button("Cancel") { self.result = nil }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 110)
                                Button(plan.total == 0 ? "Done" : "Move \(plan.total) items") { store.apply(plan); self.result = nil }
                                    .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 180)
                            }
                            Text("Afterwards, move the export file to the Trash and empty it. It holds your passwords unprotected.")
                                .font(.plex(12)).foregroundStyle(Ink.amber)
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Eyebrow("Security").padding(.top, 8)
                Panel {
                    VStack(spacing: 0) {
                        if VaultCrypto.biometryAvailable {
                            InkToggle(isOn: $bio, label: "Unlock with Touch ID").padding(.horizontal, 16).padding(.vertical, 10)
                            Hairline()
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Lock when the Mac is idle for").font(.plex(14)).foregroundStyle(Ink.text)
                                Text("Vault always locks when the Mac sleeps or the screen locks.").font(.plex(12)).foregroundStyle(Ink.muted)
                            }
                            Spacer()
                            Picker("", selection: $lockAfter) {
                                Text("5 minutes").tag(300); Text("15 minutes").tag(900); Text("30 minutes").tag(1800)
                                Text("1 hour").tag(3600); Text("4 hours").tag(14400); Text("8 hours").tag(MacLock.longest)
                            }
                            .labelsHidden().frame(width: 140)
                        }
                        .padding(16)
                        Hairline()
                        HStack {
                            Text("Master password").font(.plex(14)).foregroundStyle(Ink.text)
                            Spacer()
                            CapsButton("Change") { changingMaster = true }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
                .sheet(isPresented: $changingMaster) { MacChangeMaster() }
                Eyebrow("Erase").padding(.top, 8)
                MacErasePanel()
                Eyebrow("AutoFill").padding(.top, 8)
                Text("Open System Settings, then General, then AutoFill & Passwords, and turn on Vault.").font(.plex(13)).foregroundStyle(Ink.mid)
                if AppLinks.privacy != nil || AppLinks.support != nil {
                    Eyebrow("About").padding(.top, 8)
                    HStack(spacing: 20) {
                        if let url = AppLinks.privacy { Link("Privacy policy", destination: url) }
                        if let url = AppLinks.support { Link("Help and support", destination: url) }
                    }
                    .font(.plex(13)).tint(Ink.amber)
                }
                if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            }
            .padding(32).frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .onAppear { bio = store.hasBiometrics; lockAfter = MacLock.seconds }
        .onChange(of: lockAfter) { _, v in MacLock.seconds = v }
        .onChange(of: bio) { _, v in
            guard v != store.hasBiometrics else { return }
            do { try store.setBiometrics(v) } catch { self.error = error.localizedDescription; bio = store.hasBiometrics }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .commaSeparatedText, .json, .plainText]) { res in
            guard case .success(let url) = res else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            do { result = try DashlaneImport.read(data: Data(contentsOf: url), filename: url.lastPathComponent); error = nil }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Registers vault-mcp with Claude Code (user scope) by running `claude mcp add`.
enum MCPSetup {
    static var helperPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/vault-mcp").path }
    static var isInstalled: Bool {
        guard let d = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")),
              let s = String(data: d, encoding: .utf8) else { return false }
        return s.contains("vault-mcp")
    }
    static func install() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "claude mcp remove -s user vault >/dev/null 2>&1; claude mcp add -s user vault -- '\(helperPath)'"]
        try? p.run(); p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

// MARK: Mac components

struct MacSearch: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(Ink.muted)).textFieldStyle(.plain).font(.plex(14)).foregroundStyle(Ink.text)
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
                Button(plan.total == 0 ? "Done" : "Move \(plan.total) items") { store.apply(plan); done() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 180)
            }
        }
        .padding(28).frame(width: 620).background(Ink.bg)
    }
    private func row(_ k: String, _ n: Int) -> some View {
        HStack { Text(k).font(.plex(14)).foregroundStyle(Ink.text); Spacer(); Text("\(n)").font(.mono(15, .medium)).foregroundStyle(Ink.text) }
            .padding(.horizontal, 16).frame(height: 42)
    }
}
