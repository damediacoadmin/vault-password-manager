import SwiftUI
import UniformTypeIdentifiers

// MARK: - Health

/// Last breach check, shared so the Vault list and Health agree on what needs fixing. Memory only.
@MainActor final class BreachState: ObservableObject {
    static let shared = BreachState()
    @Published var breached: Set<UUID> = []
    @Published var checkedAt: Date?
    @Published var checking = false
    /// Real progress of the running check: range lookups finished and total, plus passwords being checked.
    @Published var lookupsDone = 0
    @Published var lookupsTotal = 0
    @Published var passwordsChecked = 0

    func check(_ items: [VaultItem]) {
        guard !checking, !items.isEmpty else { return }
        checking = true
        lookupsDone = 0; lookupsTotal = 0
        passwordsChecked = items.filter { $0.kind == .login && !$0.password.isEmpty }.count
        Task {
            breached = await BreachCheck.breachedIDs(items) { [weak self] done, total in
                self?.lookupsDone = done; self?.lookupsTotal = total
            }
            checkedAt = Date()
            checking = false
        }
    }

    func clear() { breached = []; checkedAt = nil }
}

struct HealthView: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject private var breaches = BreachState.shared
    @State private var showing: ListBox?
    private var breached: Set<UUID> { breaches.breached }
    private var checkedAt: Date? { breaches.checkedAt }
    private var checking: Bool { breaches.checking }

    var body: some View {
        NavigationStack {
            content(HealthReport.build(store.items, breachedIDs: breached))
                .navigationTitle("Health")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: check) { Label("Check for Breaches", systemImage: "arrow.clockwise") }
                            .disabled(checking || store.items.isEmpty)
                    }
                }
                .task { if checkedAt == nil { check() } }
                .sheet(item: $showing) { box in
                    NavigationStack { ItemListView(title: box.title, ids: box.ids) }
                }
        }
    }

    private func content(_ r: HealthReport) -> some View {
        List {
            Section {
                HStack(spacing: 20) {
                    ZStack {
                        DialMark(progress: Double(r.score) / 100, lit: r.toFix > 0 ? Ink.amber : Ink.green, index: nil, showsCenter: false, weight: 0.045)
                        VStack(spacing: 0) {
                            Text("\(r.score)").font(.system(.largeTitle, design: .rounded).weight(.semibold)).monospacedDigit()
                                .foregroundStyle(Ink.text)
                            Text("of 100").font(.caption).foregroundStyle(Ink.muted)
                        }
                    }
                    .frame(width: 128, height: 128)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.toFix == 0 ? "All clear" : "\(r.toFix) login\(r.toFix == 1 ? "" : "s") to fix")
                            .font(.title2.weight(.semibold)).foregroundStyle(r.toFix == 0 ? Ink.text : Ink.amber)
                        Text(r.toFix == 0 ? "Every login is strong and unique." : "Each fix raises your score.")
                            .font(.subheadline).foregroundStyle(Ink.mid)
                        Text("Scored on \(r.total) login\(r.total == 1 ? "" : "s"). Cards and notes aren't scored.").font(.footnote).foregroundStyle(Ink.muted)
                            .padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Health score \(r.score) out of 100. \(r.toFix) logins to fix.")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4))
            }
            Section {
                row("Found in a Breach", "exclamationmark.octagon", r.breached, severe: true)
                row("Reused", "arrow.triangle.2.circlepath", r.reused.flatMap { $0 })
                row("Weak", "lock.open", r.weak)
                row("Older Than 2 Years", "clock", r.old, quiet: true)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if checking {
                        BreachProgress(done: breaches.lookupsDone, total: breaches.lookupsTotal, passwords: breaches.passwordsChecked)
                    } else if let checkedAt {
                        Text("Breaches last checked at \(checkedAt.formatted(date: .omitted, time: .shortened)).")
                    }
                    Text("Breach checks send only the first 5 characters of a scrambled fingerprint, never a password.")
                }
            }
        }
        .inkList()
    }

    private func row(_ title: String, _ symbol: String, _ items: [VaultItem], quiet: Bool = false, severe: Bool = false) -> some View {
        let tone = items.isEmpty ? Ink.muted : severe ? Ink.red : quiet ? Ink.mid : Ink.amber
        return Button { if !items.isEmpty { showing = ListBox(title: title, ids: items.map(\.id)) } } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(tone).frame(width: 24)
                Text(title).foregroundStyle(Ink.text)
                Spacer()
                Text("\(items.count)").monospacedDigit().foregroundStyle(severe && !items.isEmpty ? Ink.amber : tone)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(items.isEmpty ? .clear : Ink.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(items.isEmpty)
        .listRowBackground(Ink.row)
        .accessibilityElement(children: .combine)
    }

    private func check() { breaches.check(store.items) }
}

/// The score as the icon's dial: the ring fills clockwise to the score, amber while there is work to do.
struct HealthDial: View {
    let score: Int
    let toFix: Int
    var body: some View {
        let n = 24
        let lit = Int((Double(score) / 100 * Double(n)).rounded())
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2
            let inner = outer * 0.74
            for i in 0..<n {
                let a = Double(i) / Double(n) * 2 * .pi - .pi / 2
                var p = Path()
                p.move(to: CGPoint(x: c.x + cos(a) * inner, y: c.y + sin(a) * inner))
                p.addLine(to: CGPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
                let color = i < lit ? (toFix > 0 ? Ink.amber : Ink.green) : Ink.line
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: max(3, outer * 0.075), lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The breach check's real progress: one lookup per 5-character fingerprint prefix, counted as each returns.
struct BreachProgress: View {
    let done: Int
    let total: Int
    let passwords: Int
    var body: some View {
        HStack(spacing: 10) {
            DialMark(ticks: 24, progress: total == 0 ? 0 : Double(done) / Double(total), lit: Ink.amber, showsCenter: false)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Checking \(passwords) password\(passwords == 1 ? "" : "s") against known breaches")
                Text(total == 0 ? "Preparing fingerprints" : "\(done) of \(total) lookups done")
                    .font(.footnote.monospacedDigit())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ListBox: Identifiable { let id = UUID(); let title: String; let ids: [UUID] }

struct ItemListView: View {
    @EnvironmentObject var store: VaultStore
    let title: String
    let ids: [UUID]
    /// Live from the store, so a deleted or fixed login drops out right away.
    private var items: [VaultItem] { ids.compactMap { id in store.items.first { $0.id == id } } }
    @Environment(\.dismiss) var dismiss
    var body: some View {
        List {
            Section {
                ForEach(items) { it in
                    NavigationLink { ItemDetailView(id: it.id) } label: { ItemRow(item: it) }
                        .listRowBackground(Ink.row)
                }
            }
        }
        .inkList()
        .overlay { if items.isEmpty { ContentUnavailableView("All fixed", systemImage: "checkmark.shield") } }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
    }
}

// MARK: - Generator

struct GeneratorView: View {
    @State private var options = PasswordGenerator.saved
    @State private var value = PasswordGenerator.make(PasswordGenerator.saved)
    @State private var copies = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    InkSegmented(selection: $options.style, options: PasswordGenerator.Options.Style.allCases) { $0.rawValue }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(colored(value)).font(.mono(22, .medium, relativeTo: .title3))
                            .lineLimit(3).minimumScaleFactor(0.7).textSelection(.enabled)
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .contentTransition(.opacity)
                        let s = PasswordGenerator.strength(value)
                        let bits = Int(PasswordGenerator.entropy(value))
                        HStack(spacing: 10) {
                            MiniDial(progress: min(Double(bits) / 80, 1), tone: s == .weak ? Ink.red : Ink.amber, size: 22)
                            Text("\(s.rawValue.uppercased()) · \(bits) BITS")
                                .font(.mono(12, .medium, relativeTo: .footnote)).tracking(1)
                                .foregroundStyle(s == .weak ? Ink.red : Ink.mid)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Ink.row)
                }
                Section {
                    HStack(spacing: 10) {
                        Button { withAnimation(.snappy) { value = PasswordGenerator.make(options) } } label: {
                            Label("New Password", systemImage: "arrow.clockwise").labelStyle(.titleOnly)
                        }
                        .buttonStyle(InkButtonStyle(kind: .secondary))
                        Button { Clipboard.copy(value); copies += 1 } label: {
                            Label("Copy", systemImage: "doc.on.doc").labelStyle(.titleOnly)
                        }
                        .buttonStyle(InkButtonStyle(kind: .primary))
                    }
                    .frame(maxWidth: 440)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if options.style == .words {
                        TickSlider(label: "Words", value: $options.wordCount, range: 3...10)
                            .listRowBackground(Ink.row)
                        Toggle("Capital letters", isOn: $options.capitals).tint(Ink.amber).listRowBackground(Ink.row)
                        Toggle("Add a number", isOn: $options.number).tint(Ink.amber).listRowBackground(Ink.row)
                    } else {
                        TickSlider(label: "Length", value: $options.length, range: 12...64)
                            .listRowBackground(Ink.row)
                        Toggle("Symbols", isOn: $options.symbols).tint(Ink.amber).listRowBackground(Ink.row)
                    }
                } footer: {
                    Text(options.style == .words ? "Easy to type on a TV, and it would take centuries to guess." : "Random characters pack the most strength into the fewest letters.")
                }
            }
            .inkList()
            .listSectionSpacing(16)
            .navigationTitle("Generator")
            .sensoryFeedback(.success, trigger: copies)
            .sensoryFeedback(.selection, trigger: value)
            .onChange(of: options) { _, o in value = PasswordGenerator.make(o); PasswordGenerator.saved = o }
        }
    }


    private func colored(_ s: String) -> AttributedString {
        if options.style == .characters {
            // Letters in white, digits and symbols in amber, so look-alike characters are easier to tell apart.
            var a = AttributedString()
            for ch in s {
                var c = AttributedString(String(ch))
                c.foregroundColor = ch.isLetter ? Ink.text : Ink.amber
                a += c
            }
            return a
        }
        var a = AttributedString()
        for part in s.split(separator: "-", omittingEmptySubsequences: false).enumerated() {
            if part.offset > 0 { var dash = AttributedString("-"); dash.foregroundColor = Ink.muted; a += dash }
            var p = AttributedString(String(part.element))
            p.foregroundColor = part.element.first?.isUppercase == true ? Ink.amber : Ink.text
            a += p
        }
        return a
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var importing = false
    @State private var importResult: DashlaneImport.Result?
    @State private var error: String?
    @State private var changing = false
    @State private var confirmErase = false
    @State private var bio = false
    @State private var lockAfter = VaultStore.autoLockSeconds

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        DialMark(lit: Ink.amber, weight: 0.045).frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(store.items.count) item\(store.items.count == 1 ? "" : "s"), sealed").font(.headline).foregroundStyle(Ink.text)
                            Text("ENCRYPTED · " + (lockAfter == 0 ? "LOCKS RIGHT AWAY" : "LOCKS AFTER \(lockShort)")).font(.mono(11, .medium, relativeTo: .footnote)).tracking(1).foregroundStyle(Ink.mid)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                Section("Security") {
                    if VaultCrypto.biometryAvailable {
                        Toggle("Unlock with \(VaultCrypto.biometryName())", isOn: $bio).tint(Ink.amber).listRowBackground(Ink.row)
                    }
                    Menu {
                        Picker("Lock After", selection: $lockAfter) {
                            Text("Right away").tag(0); Text("1 minute").tag(60); Text("5 minutes").tag(300); Text("15 minutes").tag(900); Text("1 hour").tag(3600)
                        }
                    } label: {
                        HStack {
                            Text("Lock After").foregroundStyle(Ink.text)
                            Spacer()
                            Text(lockLabel).foregroundStyle(Ink.mid)
                            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Ink.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Lock After, \(lockLabel)")
                    .listRowBackground(Ink.row)
                    navRow("Change Master Password") { changing = true }
                    Button { store.lock() } label: { Text("Lock Now").fontWeight(.semibold).foregroundStyle(Ink.amber) }
                        .listRowBackground(Ink.row)
                }
                QuickUsernamesSection()
                SyncSections(sync: sync)
                Section {
                    navRow("Import from Dashlane or CSV") { importing = true }
                } header: {
                    Text("Move to Vault")
                } footer: {
                    Text("Choose the .zip or .csv file Dashlane made. It is read on this iPhone only. Delete the file afterwards, since it holds your passwords unprotected.")
                }
                Section {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link(destination: url) {
                            HStack {
                                Text("Open Settings").foregroundStyle(Ink.text)
                                Spacer()
                                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
                            }
                        }
                        .listRowBackground(Ink.row)
                    }
                } header: {
                    Text("AutoFill")
                } footer: {
                    Text("In Settings, tap General, then AutoFill & Passwords, and turn on Vault.")
                }
                Section("About") {
                    info("Items", "\(store.items.count)")
                    info("Encryption", "AES-256-GCM")
                    info("Key storage", "Secure Enclave")
                    info("Version", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    if let url = AppLinks.privacy { linkRow("Privacy Policy", url) }
                    if let url = AppLinks.support { linkRow("Help and Support", url) }
                    NavigationLink("Diagnostics") { DiagnosticsView() }.listRowBackground(Ink.row)
                }
                Section {
                    Button("Erase Vault from This iPhone", role: .destructive) { confirmErase = true }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Ink.row)
                } footer: {
                    if let error { Text(error).foregroundStyle(Ink.red) }
                }
            }
            .inkList()
            .listSectionSpacing(28)
            .dismissesKeyboard()
            .navigationTitle("Settings")
            .onAppear { bio = store.hasBiometrics; lockAfter = VaultStore.autoLockSeconds }
            .onChange(of: bio) { _, v in
                guard v != store.hasBiometrics else { return }
                do { try store.setBiometrics(v) } catch { self.error = error.localizedDescription; bio = store.hasBiometrics }
            }
            .onChange(of: lockAfter) { _, v in store.setAutoLock(v) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .commaSeparatedText, .json, .plainText]) { res in
                switch res {
                case .success(let url):
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    do { importResult = try DashlaneImport.read(data: Data(contentsOf: url), filename: url.lastPathComponent); error = nil }
                    catch { self.error = error.localizedDescription }
                case .failure(let e): error = e.localizedDescription
                }
            }
            .sheet(item: $importResult) { r in
                NavigationStack { ImportReview(result: r) { importResult = nil } }
            }
            .sheet(isPresented: $changing) { NavigationStack { ChangeMasterView() } }
            .confirmationDialog("Erase every item from this iPhone? This cannot be undone.", isPresented: $confirmErase, titleVisibility: .visible) {
                if sync.enabled && Sync.configured {
                    Button("Erase and delete synced copy", role: .destructive) {
                        Task {
                            do { try await sync.deleteServerCopy(); store.eraseEverything(); error = nil }
                            catch { self.error = "Nothing was erased. " + error.localizedDescription }
                        }
                    }
                    Button("Erase from this iPhone only", role: .destructive) { store.eraseEverything() }
                } else {
                    Button("Erase vault", role: .destructive) { store.eraseEverything() }
                }
            }
        }
    }

    private var lockShort: String {
        lockAfter < 60 ? "\(lockAfter) SEC" : lockAfter % 3600 == 0 ? "\(lockAfter / 3600) HR" : "\(lockAfter / 60) MIN"
    }

    private var lockLabel: String {
        switch lockAfter { case 0: return "Right away"; case 60: return "1 minute"; case 300: return "5 minutes"; case 900: return "15 minutes"; case 3600: return "1 hour"; default: return "\(lockAfter / 60) minutes" }
    }

    private func navRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Ink.text)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Ink.row)
    }

    private func linkRow(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Text(title).foregroundStyle(Ink.text)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
            }
        }
        .listRowBackground(Ink.row)
    }

    private func info(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).foregroundStyle(Ink.muted) }
            .foregroundStyle(Ink.text)
            .listRowBackground(Ink.row)
    }
}

/// Technical traces for troubleshooting AutoFill and app-to-app transfers. No secrets.
struct DiagnosticsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                AutoFillTraceView()
                TransferTrace()
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Ink.bg.ignoresSafeArea())
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ImportReview: View {
    @EnvironmentObject var store: VaultStore
    let result: DashlaneImport.Result
    var done: () -> Void

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(result.items.count) items ready to move").font(.title2.weight(.semibold)).foregroundStyle(Ink.text)
                    Text("Read on this iPhone only from \(result.files.joined(separator: ", ")).").font(.subheadline).foregroundStyle(Ink.mid)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
            }
            Section {
                line("Logins", result.count(.login))
                line("One-time codes, inside logins", result.otpCount)
                line("Secure notes", result.count(.note))
                line("Cards and bank accounts", result.count(.card) + result.count(.bank))
                line("IDs and personal info", result.count(.identity) + result.count(.personal))
            } footer: {
                if !result.passkeySites.isEmpty {
                    Text("\(result.passkeySites.count) sites used a passkey that a file cannot carry. Set them up again: \(result.passkeySites.joined(separator: ", ")).")
                        .foregroundStyle(Ink.amber)
                }
            }
            Section {
                Button("Move \(result.items.count) Items") { store.add(result.items); done() }
                    .buttonStyle(InkButtonStyle(kind: .primary))
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
        }
        .inkList()
        .navigationTitle("Move from Dashlane")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) } }
    }

    private func line(_ k: String, _ n: Int) -> some View {
        LabeledContent(k) { Text("\(n)").monospacedDigit().foregroundStyle(Ink.mid) }
            .foregroundStyle(Ink.text)
            .listRowBackground(Ink.row)
    }
}

struct ChangeMasterView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @State private var error: String?

    private var valid: Bool { new.count >= 12 && new == confirm && !current.isEmpty }

    var body: some View {
        Form {
            Section {
                SecureField("Current master password", text: $current).textContentType(.password).listRowBackground(Ink.row)
            }
            Section {
                SecureField("New master password", text: $new).textContentType(.newPassword).listRowBackground(Ink.row)
                SecureField("Type it again", text: $confirm).textContentType(.newPassword).listRowBackground(Ink.row)
            } footer: {
                if let error { Text(error).foregroundStyle(Ink.red) }
                else if !confirm.isEmpty && new != confirm { Text("The two new passwords don't match yet.") }
                else { Text("At least 12 characters. Five random words works well.") }
            }
        }
        .inkList()
        .dismissesKeyboard()
        .navigationTitle("Master Password").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                SaveButton {
                    do { try store.changeMaster(current: current, new: new); dismiss() } catch { self.error = error.localizedDescription }
                }
                .disabled(!valid)
            }
        }
    }
}
