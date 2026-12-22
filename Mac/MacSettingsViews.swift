import SwiftUI
import UniformTypeIdentifiers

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
                            Text(connected ? String(localized: "Connected to Claude Code") : String(localized: "Not connected yet")).font(.plex(14, .medium)).foregroundStyle(Ink.text)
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
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue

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
                            Text(plan.total == 0 ? String(localized: "Everything is already in Vault") : "\(plan.total) items ready to move\(result.source.map { " from \($0)" } ?? "")")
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
                Eyebrow("Appearance").padding(.top, 8)
                Panel {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 320)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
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
