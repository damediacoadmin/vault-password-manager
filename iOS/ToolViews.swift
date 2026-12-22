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
    /// Set when the last check could not finish (offline, server error). The previous result stays.
    @Published var failure: String?

    func check(_ items: [VaultItem]) {
        guard !checking, !items.isEmpty else { return }
        checking = true
        failure = nil
        lookupsDone = 0; lookupsTotal = 0
        passwordsChecked = items.filter { $0.kind == .login && !$0.password.isEmpty }.count
        Task {
            do {
                // The task already holds self until the check ends, so the progress callback does too.
                breached = try await BreachCheck.breachedIDs(items) { done, total in
                    self.lookupsDone = done; self.lookupsTotal = total
                }
                checkedAt = Date()
            } catch {
                failure = BreachCheck.Failure().localizedDescription
            }
            checking = false
        }
    }

    func clear() { breached = []; checkedAt = nil; failure = nil }
}

struct HealthView: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject private var breaches = BreachState.shared
    @State private var showing: ListBox?
    @State private var breachChoice = BreachSettings.choice
    private var breached: Set<UUID> { breaches.breached }
    private var checkedAt: Date? { breaches.checkedAt }
    private var checking: Bool { breaches.checking }

    var body: some View {
        NavigationStack {
            content(HealthReport.build(store.items, breachedIDs: breached))
                .navigationTitle("Health")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: turnOnAndCheck) { Label("Check for Breaches", systemImage: "arrow.clockwise") }
                            .disabled(checking || store.items.isEmpty)
                    }
                }
                .task { if checkedAt == nil, breaches.failure == nil, breachChoice == true { check() } }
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
                        Text(r.toFix == 0 ? (checkedAt == nil ? String(localized: "No weak or reused logins") : String(localized: "All clear"))
                                          : String(AttributedString(localized: "^[\(r.toFix) login](inflect: true) to fix").characters))
                            .font(.title2.weight(.semibold)).foregroundStyle(r.toFix == 0 ? Ink.text : Ink.amber)
                        Text(r.toFix == 0 ? (checkedAt == nil ? String(localized: "Not checked for breaches yet.") : String(localized: "Every login is strong and unique."))
                                          : String(localized: "Each fix raises your score."))
                            .font(.subheadline).foregroundStyle(Ink.mid)
                        Text(String(AttributedString(localized: "Scored on ^[\(r.total) login](inflect: true). Cards and notes aren't scored.").characters)).font(.footnote).foregroundStyle(Ink.muted)
                            .padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Health score \(r.score) out of 100. \(r.toFix) logins to fix.")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4))
            }
            if breachChoice == nil { breachOptIn }
            Section {
                row("Found in a Breach", "exclamationmark.octagon", r.breached, severe: true, unknown: checkedAt == nil)
                row("Reused", "arrow.triangle.2.circlepath", r.reused.flatMap { $0 })
                row("Weak", "lock.open", r.weak)
                row("Older Than 2 Years", "clock", r.old, quiet: true)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if checking {
                        BreachProgress(done: breaches.lookupsDone, total: breaches.lookupsTotal, passwords: breaches.passwordsChecked)
                    } else if let failure = breaches.failure {
                        Text(failure).foregroundStyle(Ink.amber)
                        if let checkedAt {
                            Text("Results shown are from the last completed check at \(checkedAt.formatted(date: .omitted, time: .shortened)).")
                        }
                    } else if let checkedAt {
                        Text("Breaches last checked at \(checkedAt.formatted(date: .omitted, time: .shortened)).")
                    } else if breachChoice == false {
                        Text("Breach checks are off. Tap the refresh button to check now.")
                    }
                    Text("Breach checks send only the first 5 characters of a scrambled fingerprint, never a password.")
                }
            }
        }
        .inkList()
    }

    private func row(_ title: String, _ symbol: String, _ items: [VaultItem], quiet: Bool = false, severe: Bool = false, unknown: Bool = false) -> some View {
        let tone = items.isEmpty ? Ink.muted : severe ? Ink.red : quiet ? Ink.mid : Ink.amber
        return Button { if !items.isEmpty { showing = ListBox(title: title, ids: items.map(\.id)) } } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(tone).frame(width: 24)
                Text(LocalizedStringKey(title)).foregroundStyle(Ink.text)
                Spacer()
                Text(unknown && items.isEmpty ? String(localized: "Not checked") : "\(items.count)").monospacedDigit().foregroundStyle(severe && !items.isEmpty ? Ink.amber : tone)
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

    private func turnOnAndCheck() {
        BreachSettings.choice = true; breachChoice = true
        check()
    }

    /// Shown once, before anything is sent: what a breach check does and a choice to turn it on.
    private var breachOptIn: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Check for breached passwords?").font(.headline).foregroundStyle(Ink.text)
                Text("Vault can look up your passwords in the Have I Been Pwned list of leaked passwords. Only the first 5 characters of a scrambled fingerprint of each password leave your iPhone, never the password. Nothing is checked until you turn this on.")
                    .font(.subheadline).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Turn On Breach Checks", action: turnOnAndCheck)
                        .buttonStyle(.borderedProminent).tint(Ink.amber).foregroundStyle(Ink.bg)
                    Button("Not Now") { BreachSettings.choice = false; breachChoice = false }
                        .buttonStyle(.bordered).tint(Ink.mid)
                }
                .padding(.top, 4)
            }
            .padding(.vertical, 6)
            .listRowBackground(Ink.row)
        }
    }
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
                Text(String(AttributedString(localized: "Checking ^[\(passwords) password](inflect: true) against known breaches").characters))
                Text(total == 0 ? String(localized: "Preparing fingerprints") : "\(done) of \(total) lookups done")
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
    @Environment(\.dynamicTypeSize) private var genTypeSize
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
                            Text("\(Bundle.main.localizedString(forKey: s.rawValue, value: s.rawValue, table: nil).uppercased()) · \(bits) BITS")
                                .font(.mono(12, .medium, relativeTo: .footnote)).tracking(1)
                                .foregroundStyle(s == .weak ? Ink.red : Ink.mid)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Ink.row)
                }
                Section {
                    // Side by side normally; stacked at the accessibility text sizes so neither label breaks.
                    (genTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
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
                    Text(options.style == .words ? String(localized: "Easy to type on a TV, and it would take centuries to guess.") : String(localized: "Random characters pack the most strength into the fewest letters."))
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
    @State private var scanning = false
    @State private var error: String?
    @State private var changing = false
    @State private var confirmErase = false
    @State private var provingErase = false
    @State private var bio = false
    @State private var lockAfter = VaultStore.autoLockSeconds
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue
    @AppStorage(SiteIcons.settingKey) private var siteIcons = false
    @StateObject private var syncScreens = SyncScreens()
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Side by side normally; stacked at the accessibility text sizes so nothing is cut off.
    private var rowLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    rowLayout {
                        DialMark(lit: Ink.amber, weight: 0.045).frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(AttributedString(localized: "^[\(store.items.count) item](inflect: true), sealed").characters)).font(.headline).foregroundStyle(Ink.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text((String(localized: "Encrypted") + " · " + (lockAfter == 0 ? String(localized: "Locks right away") : String(localized: "Locks after \(lockShort)"))).uppercased()).font(.mono(11, .medium, relativeTo: .footnote)).tracking(1).foregroundStyle(Ink.mid)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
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
                        rowLayout {
                            Text("Lock After").foregroundStyle(Ink.text)
                            if !typeSize.isAccessibilitySize { Spacer() }
                            HStack {
                                Text(lockLabel).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Ink.muted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Lock After, \(lockLabel)")
                    .listRowBackground(Ink.row)
                    navRow("Change Master Password") { changing = true }
                    Button { store.lock() } label: { Text("Lock Now").fontWeight(.semibold).foregroundStyle(Ink.amber) }
                        .listRowBackground(Ink.row)
                }
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .tint(Ink.mid)
                    .listRowBackground(Ink.row)
                    Toggle("Website Icons", isOn: $siteIcons).tint(Ink.amber).listRowBackground(Ink.row)
                        .onChange(of: siteIcons) { _, on in if !on { SiteIcons.shared.forgetAll() } }
                } header: {
                    Text("Look")
                } footer: {
                    Text("Website Icons asks each saved site for its own icon, so those sites can see Vault fetched it. No other service is used, and icons are never saved on this \(Device.word).")
                }
                QuickUsernamesSection()
                SyncSections(sync: sync, screens: syncScreens)
                BackupSection()
                Section {
                    navRow("Import Passwords") { importing = true }
                    navRow("Scan Authenticator Export") { scanning = true }
                } header: {
                    Text("Move to Vault")
                } footer: {
                    Text("Choose an export from Dashlane, 1Password, Bitwarden, LastPass, Chrome or Apple Passwords. It is read on this \(Device.word) only. Delete the file afterwards, since it holds your passwords unprotected. To bring codes from Google Authenticator, choose Transfer accounts there and scan its QR code.")
                }
                Section {
                    AutoFillStep().listRowBackground(Ink.row)
                } header: {
                    Text("AutoFill")
                }
                Section("About") {
                    info("Items", "\(store.items.count)")
                    info("Encryption", "AES-256-GCM")
                    info("Key storage", "Secure Enclave")
                    info("Version", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    if let url = AppLinks.privacy { linkRow("Privacy Policy", url) }
                    if let url = AppLinks.support { linkRow("Help and Support", url) }
                    NavigationLink("Diagnostics") { DiagnosticsView() }.listRowBackground(Ink.row)
                    NavigationLink { TrashView() } label: {
                        HStack { Text("Trash"); Spacer(); Text("\(store.trashedItems.count)").foregroundStyle(Ink.muted) }
                    }
                    .listRowBackground(Ink.row)
                }
                Section {
                    Button("Erase Vault from This iPhone", role: .destructive) {
                        // Face ID first, or the master password, so a borrowed unlocked phone cannot erase it.
                        Task { if await store.confirmOwner(reason: "erase Vault from this \(Device.word)") { confirmErase = true } else { provingErase = true } }
                    }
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
            .importFlow(isPresented: $importing, scanning: $scanning)
            .syncScreens(syncScreens, sync: sync)
            .sheet(isPresented: $changing) { NavigationStack { ChangeMasterView() } }
            .sheet(isPresented: $provingErase) {
                NavigationStack { EraseProofView { provingErase = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { confirmErase = true } } }
            }
            .confirmationDialog("Erase every item from this \(Device.word)? This cannot be undone.", isPresented: $confirmErase, titleVisibility: .visible) {
                if sync.enabled && Sync.configured {
                    Button("Erase and delete synced copy", role: .destructive) {
                        Task {
                            do { try await sync.deleteServerCopy(); store.eraseEverything(); error = nil }
                            catch { self.error = "Nothing was erased. " + error.localizedDescription }
                        }
                    }
                    Button("Erase from this \(Device.word) only", role: .destructive) { store.eraseEverything() }
                } else {
                    Button("Erase vault", role: .destructive) { store.eraseEverything() }
                }
            }
        }
    }

    private var lockShort: String {
        lockAfter < 60 ? "\(lockAfter) SEC" : lockAfter % 3600 == 0 ? "\(lockAfter / 3600) H" : "\(lockAfter / 60) MIN"
    }

    private var lockLabel: String {
        switch lockAfter { case 0: return String(localized: "Right away"); case 60: return String(localized: "1 minute"); case 300: return String(localized: "5 minutes"); case 900: return String(localized: "15 minutes"); case 3600: return String(localized: "1 hour"); default: return String(localized: "\(lockAfter / 60) minutes") }
    }

    private func navRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(LocalizedStringKey(title)).foregroundStyle(Ink.text)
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
                Text(LocalizedStringKey(title)).foregroundStyle(Ink.text)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
            }
        }
        .listRowBackground(Ink.row)
    }

    private func info(_ k: String, _ v: String) -> some View {
        LabeledContent(LocalizedStringKey(k)) { Text(v).foregroundStyle(Ink.muted) }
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
        .contentMargins(.bottom, 88, for: .scrollContent)
        .background(Ink.bg.ignoresSafeArea())
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ImportReview: View {
    @EnvironmentObject var store: VaultStore
    let result: DashlaneImport.Result
    var done: () -> Void

    private var plan: ImportPlan { ImportPlan.make(result.items, existing: store.payload.items) }

    var body: some View {
        let plan = plan
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.total == 0 ? String(localized: "Everything is already in Vault") : "\(plan.total) items ready to move").font(.title2.weight(.semibold)).foregroundStyle(Ink.text)
                    Text("Read on this \(Device.word) only from \(result.files.joined(separator: ", ")).").font(.subheadline).foregroundStyle(Ink.mid)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
            }
            Section {
                line("New", plan.new.count)
                line("Updated", plan.updated.count)
                line("Already in Vault, skipped", plan.skipped)
                if result.skipped > 0 { line("Empty rows, skipped", result.skipped) }
            } footer: {
                if plan.differentPassword > 0 {
                    Text("\(plan.differentPassword) logins have a different password from the one in Vault. Both are kept, so check them in Health afterwards.")
                } else if !plan.updated.isEmpty {
                    Text("Updated items only gain what they were missing, such as a one-time code. Passwords in Vault are never replaced.")
                }
            }
            Section {
                line("Logins", result.count(.login))
                line("One-time codes, inside logins", result.otpCount)
                line("Secure notes", result.count(.note))
                line("Cards and bank accounts", result.count(.card) + result.count(.bank))
                line("IDs and personal info", result.count(.identity) + result.count(.personal))
            } header: {
                Text("In this file")
            } footer: {
                if !result.passkeySites.isEmpty {
                    Text("\(result.passkeySites.count) sites used a passkey that a file cannot carry. Set them up again: \(result.passkeySites.joined(separator: ", ")).")
                        .foregroundStyle(Ink.amber)
                }
            }
            Section {
                Button(plan.total == 0 ? "Done" : "Move \(plan.total) Items") { store.apply(plan); done() }
                    .buttonStyle(InkButtonStyle(kind: .primary))
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
        }
        .inkList()
        .navigationTitle(result.source.map { "Move from \($0)" } ?? "Review Import")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) } }
    }

    private func line(_ k: String, _ n: Int) -> some View {
        LabeledContent(LocalizedStringKey(k)) { Text("\(n)").monospacedDigit().foregroundStyle(Ink.mid) }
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
    @State private var working = false

    private var valid: Bool { PasswordGenerator.masterOK(new) && new == confirm && !current.isEmpty && !working }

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
                else if new.count >= 12, let p = PasswordGenerator.masterProblem(new) { Text(p).foregroundStyle(Ink.amber) }
                else { Text("At least 12 characters. Five random words works well. A browser linked to this vault will then ask you to scan its QR code once instead of taking the old password.") }
            }
        }
        .inkList()
        .dismissesKeyboard()
        .navigationTitle("Master Password").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                SaveButton {
                    working = true; error = nil
                    Task {
                        do { try await store.changeMasterAsync(current: current, new: new); dismiss() }
                        catch { self.error = error.localizedDescription }
                        working = false
                    }
                }
                .disabled(!valid)
            }
        }
    }
}

/// Asks for the master password before Erase when Face ID was not used.
struct EraseProofView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) private var dismiss
    let proved: () -> Void
    @State private var master = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                SecureField("Master password", text: $master).textContentType(.password).listRowBackground(Ink.row)
                    .onSubmit(check)
            } footer: {
                if let error { Text(error).foregroundStyle(Ink.red) }
                else { Text("Enter your master password to erase Vault from this \(Device.word).") }
            }
            Section {
                Button("Continue", role: .destructive, action: check).disabled(master.isEmpty).listRowBackground(Ink.row)
            }
        }
        .inkList()
        .navigationTitle("Confirm It's You")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }

    private func check() {
        let pw = master; master = ""
        Task {
            do { try await store.verifyMasterAsync(pw); proved() }
            catch { self.error = error.localizedDescription }
        }
    }
}
