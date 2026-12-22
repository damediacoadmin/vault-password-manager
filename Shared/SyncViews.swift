import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// QR code drawn on the device. It carries only the sync code; joining also needs the recovery code.
struct QRCodeImage: View {
    let text: String
    var body: some View {
        if let img = Self.make(text) {
            Image(decorative: img, scale: 1).interpolation(.none).resizable().scaledToFit()
                .padding(12).background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Sync QR code")
        }
    }
    static func make(_ s: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }
}

/// Live sync badge for headers: amber dot when synced, grey when off or offline.
struct SyncBadge: View {
    @ObservedObject var sync: Sync
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Eyebrow(sync.summary, color: sync.state == .synced ? Ink.text : Ink.muted)
        }
        .accessibilityElement(children: .combine)
    }
    private var color: Color {
        switch sync.state { case .synced: return Ink.amber; case .syncing: return Ink.mid; case .offline: return Ink.red; case .off: return Ink.muted }
    }
}

enum JoinLink {
    static func make(_ code: String) -> String { "vault-join:" + code }
    static func code(from s: String) -> String? {
        guard s.lowercased().hasPrefix("vault-join:") else { return nil }
        let c = String(s.dropFirst("vault-join:".count))
        return c.filter(\.isHexDigit).count == 32 ? c : nil
    }
}

/// Sync settings block used on iPhone and Mac.
struct SyncPanel: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject var sync: Sync
    @State private var joining = false
    @State private var linkingChrome = false
    @State private var rotating = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Sync")
            Panel {
                VStack(spacing: 0) {
                    InkToggle(isOn: Binding(get: { sync.enabled }, set: { sync.setEnabled($0) }),
                              label: "Sync with your other devices", detail: "Encrypted on this device first. The server can't read it.")
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    if sync.enabled {
                        Hairline()
                        HStack {
                            Text("Status").font(.plex(15)).foregroundStyle(Ink.text)
                            Spacer()
                            SyncBadge(sync: sync)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 48)
                        Hairline()
                        VStack(alignment: .leading, spacing: 8) {
                            Eyebrow("Connected devices")
                            deviceRow(Sync.thisDevice, me: true)
                            ForEach(sync.otherDevices) { deviceRow($0, me: false) }
                            if sync.otherDevices.isEmpty {
                                Text("No other device yet. Join from your other device to connect it.").font(.plex(12)).foregroundStyle(Ink.muted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        if let code = sync.syncCode {
                            Hairline()
                            VStack(alignment: .leading, spacing: 6) {
                                Eyebrow("Sync code for your other device")
                                Text(code).font(.mono(15, .medium)).foregroundStyle(Ink.amber).textSelection(.enabled)
                                QRCodeImage(text: JoinLink.make(code)).frame(width: 180, height: 180).padding(.vertical, 6)
                                Text("On the other device, choose Join a vault, then scan this QR code or type the code, and enter your saved recovery code.")
                                    .font(.plex(12)).foregroundStyle(Ink.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        }
                    }
                    #if os(iOS) && VAULT_APP
                    Hairline()
                    Button { linkingChrome = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Link a Mac or Browser").font(.plex(15)).foregroundStyle(Ink.text)
                                Text("Scan the QR code on your Mac or in the Vault Chrome extension").font(.plex(12)).foregroundStyle(Ink.muted)
                            }
                            Spacer(); Text("›").foregroundStyle(Ink.muted)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #endif
                    Hairline()
                    Button { rotating = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Rotate vault key and recovery code").font(.plex(15)).foregroundStyle(Ink.text)
                                Text("Disconnect old devices and replace the saved recovery code").font(.plex(12)).foregroundStyle(Ink.muted)
                            }
                            Spacer(); Text("›").foregroundStyle(Ink.muted)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if sync.enabled && Sync.configured {
                        Hairline()
                        Button { confirmDelete = true } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(deleting ? String(localized: "Deleting synced copy...") : String(localized: "Delete synced copy")).font(.plex(15)).foregroundStyle(Ink.red)
                                    Text("Remove your encrypted vault from the sync server").font(.plex(12)).foregroundStyle(Ink.muted)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(deleting)
                    }
                    Hairline()
                    Button { joining = true } label: {
                        HStack { Text("Join a vault from another device").font(.plex(15)).foregroundStyle(Ink.text); Spacer(); Text("›").foregroundStyle(Ink.muted) }
                            .padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let deleteNote { Text(deleteNote).font(.plex(13)).foregroundStyle(Ink.mid) }
            if !sync.enabled {
                Eyebrow("Sync server").padding(.top, 6)
                Panel { SyncServerField(sync: sync).textFieldStyle(.roundedBorder).buttonStyle(.plain).padding(16) }
            }
        }
        .confirmationDialog("Delete the synced copy from the server?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete synced copy", role: .destructive) {
                deleting = true; deleteNote = nil
                Task {
                    do { try await sync.deleteServerCopy(); deleteNote = "Synced copy deleted. Sync is off. Your items are still on this device." }
                    catch { deleteNote = error.localizedDescription }
                    deleting = false
                }
            }
        } message: {
            Text("Sync turns off and your other devices stop syncing. Your items stay on this device. To sync again later, rotate the vault key first.")
        }
        .sheet(isPresented: $joining) {
            #if VAULT_MAC_APP
            MacLinkView(sync: sync) { joining = false }
            #else
            JoinVaultView(sync: sync) { joining = false }
            #endif
        }
        .sheet(isPresented: $rotating) { RotateVaultView(sync: sync) { rotating = false } }
        #if os(iOS) && VAULT_APP
        .fullScreenCover(isPresented: $linkingChrome) { LinkChromeView(sync: sync, flow: LinkFlow()) { linkingChrome = false } }
        #endif
    }

    private func deviceRow(_ d: SyncedDevice, me: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: d.platform == "Mac" ? "laptopcomputer" : d.platform == "Chrome" || d.platform == "Firefox" ? "globe" : d.platform == "iPad" ? "ipad" : "iphone").foregroundStyle(Ink.mid).frame(width: 20)
            Text(me ? "\(d.name) (this device)" : d.name).font(.plex(14)).foregroundStyle(Ink.text)
            Spacer()
            Text(me ? "now" : d.lastSeen.formatted(.relative(presentation: .named))).font(.mono(12)).foregroundStyle(Ink.muted)
        }
    }
}

#if os(iOS)
/// State of one Link a Mac or Browser attempt. Lives in SyncScreens, outside the List, so nothing
/// that redraws Settings can reset it.
@MainActor final class LinkFlow: ObservableObject {
    @Published var request: ChromeLink.Request?
    @Published var macRequest: DeviceLink.Request?
    @Published var working = false
    @Published var browserCode = ""
    @Published var confirmationCode: String?
    @Published var error: String?
    /// Mac link: the match number both screens show, once the handshake is done.
    @Published var number: String?
    @Published var sentToMac = false
    var sender: DeviceLink.Sender?
    private var handshake: Task<Void, Never>?

    /// Right after a Mac's QR code is scanned: say hello and get the match number. Nothing secret is sent.
    func startMac(_ r: DeviceLink.Request, deviceName: String) {
        macRequest = r; error = nil; number = nil
        do { sender = try DeviceLink.Sender(request: r) } catch { self.error = DeviceLink.LinkError.bad.localizedDescription; return }
        let s = sender
        handshake = Task { @MainActor in
            do {
                LinkTrace.add("Saying hello to the Mac")
                let n = try await s!.handshake(deviceName: deviceName)
                guard sender === s else { return }
                LinkTrace.add("Showing match number")
                number = n
            } catch is CancellationError {
            } catch {
                LinkTrace.add("Hello failed: \(error.localizedDescription)")
                if sender === s { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { handshake?.cancel(); handshake = nil; sender?.cancel(); sender = nil }
    deinit { handshake?.cancel() }
}

/// What the Sync rows in Settings have open. The rows only set these; the sheets, cover and dialog are
/// attached to the Settings form itself (syncScreens), never to a List section or row. A presentation
/// attached to a Section is applied to its rows, and List can rebuild a row while its cover is up,
/// which closed the scanner on its own and dropped the screen that should follow a scan.
@MainActor final class SyncScreens: ObservableObject {
    @Published var joining = false
    @Published var rotating = false
    @Published var linking = false { didSet { if linking && !oldValue { link = LinkFlow() }; if !linking && oldValue { link.cancel() } } }
    @Published var confirmDelete = false
    @Published var deleting = false
    @Published var deleteNote: String?
    private(set) var link = LinkFlow()
}

extension View {
    func syncScreens(_ screens: SyncScreens, sync: Sync) -> some View { modifier(SyncScreensModifier(screens: screens, sync: sync)) }
}

private struct SyncScreensModifier: ViewModifier {
    @ObservedObject var screens: SyncScreens
    @ObservedObject var sync: Sync

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Delete the synced copy from the server?", isPresented: $screens.confirmDelete, titleVisibility: .visible) {
                Button("Delete synced copy", role: .destructive) {
                    screens.deleting = true; screens.deleteNote = nil
                    Task {
                        do { try await sync.deleteServerCopy(); screens.deleteNote = "Synced copy deleted. Sync is off. Your items are still on this device." }
                        catch { screens.deleteNote = error.localizedDescription }
                        screens.deleting = false
                    }
                }
            } message: {
                Text("Sync turns off and your other devices stop syncing. Your items stay on this device. To sync again later, rotate the vault key first.")
            }
            .sheet(isPresented: $screens.joining) { JoinVaultView(sync: sync) { screens.joining = false } }
            .sheet(isPresented: $screens.rotating) { RotateVaultView(sync: sync) { screens.rotating = false } }
            #if VAULT_APP
            .fullScreenCover(isPresented: $screens.linking, onDismiss: { LinkTrace.add("Link screen closed") }) {
                LinkChromeView(sync: sync, flow: screens.link) { screens.linking = false }
            }
            #endif
    }
}

/// iPhone Settings version of SyncPanel, as native form sections. Same actions and confirmations.
struct SyncSections: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject var sync: Sync
    /// Presented from the Settings form with .syncScreens, not from these sections.
    @ObservedObject var screens: SyncScreens

    var body: some View {
        Section {
            InkToggle(isOn: Binding(get: { sync.enabled }, set: { sync.setEnabled($0) }),
                      label: "Sync with Your Other Devices")
                .listRowBackground(Ink.row)
            if sync.enabled {
                LabeledContent("Status") { SyncBadge(sync: sync) }
                    .foregroundStyle(Ink.text).listRowBackground(Ink.row)
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("Encrypted on this device first. The server can't read it.")
        }
        if sync.enabled {
            Section("Connected Devices") {
                deviceRow(Sync.thisDevice, me: true)
                ForEach(sync.otherDevices) { deviceRow($0, me: false) }
            }
            if let code = sync.syncCode {
                Section {
                    VStack(spacing: 12) {
                        QRCodeImage(text: JoinLink.make(code)).frame(width: 176, height: 176)
                        Text(code).font(.mono(15, .medium)).foregroundStyle(Ink.amber).textSelection(.enabled)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .listRowBackground(Ink.row)
                } header: {
                    Text("Add Another Device")
                } footer: {
                    Text("On the other device, choose Join a vault, then scan this code or type it, and enter your saved recovery code.")
                }
            }
        }
        if !sync.enabled {
            Section("Sync Server") { SyncServerField(sync: sync).listRowBackground(Ink.row) }
        }
        Section("Devices and Keys") {
            #if VAULT_APP
            navRow("Link a Mac or Browser", "Scan the QR code on your Mac or in the Vault Chrome extension") { LinkTrace.start("Link a Mac or Browser opened"); screens.linking = true }
            #endif
            navRow("Join a Vault from Another Device", nil) { screens.joining = true }
            navRow("Rotate Vault Key and Recovery Code", "Disconnects old devices and replaces the saved recovery code") { screens.rotating = true }
            if sync.enabled && Sync.configured {
                Button { screens.confirmDelete = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(screens.deleting ? String(localized: "Deleting Synced Copy...") : String(localized: "Delete Synced Copy")).foregroundStyle(Ink.red)
                        Text("Removes your encrypted vault from the sync server").font(.footnote).foregroundStyle(Ink.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(screens.deleting)
                .listRowBackground(Ink.row)
            }
            if let deleteNote = screens.deleteNote { Text(deleteNote).font(.footnote).foregroundStyle(Ink.mid).listRowBackground(Ink.row) }
            #if VAULT_APP
            if !LinkTrace.lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last scan or link attempt (steps only, no codes or passwords)").font(.footnote).foregroundStyle(Ink.muted)
                    Text(LinkTrace.lines.joined(separator: "\n")).font(.mono(11)).foregroundStyle(Ink.mid).textSelection(.enabled)
                }
                .listRowBackground(Ink.row)
            }
            #endif
        }
    }

    private func navRow(_ title: String, _ detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(title)).foregroundStyle(Ink.text)
                    if let detail { Text(LocalizedStringKey(detail)).font(.footnote).foregroundStyle(Ink.muted) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Ink.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Ink.row)
    }

    private func deviceRow(_ d: SyncedDevice, me: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: d.platform == "Mac" ? "laptopcomputer" : d.platform == "Chrome" || d.platform == "Firefox" ? "globe" : d.platform == "iPad" ? "ipad" : "iphone")
                .foregroundStyle(Ink.mid).frame(width: 24)
            Text(me ? "\(d.name) (this device)" : d.name).foregroundStyle(Ink.text)
            Spacer()
            Text(me ? "Now" : d.lastSeen.formatted(.relative(presentation: .named))).font(.subheadline).foregroundStyle(Ink.muted)
        }
        .listRowBackground(Ink.row)
    }
}
#endif

struct RotateVaultView: View {
    @ObservedObject var sync: Sync
    var done: () -> Void
    @State private var master = ""
    @State private var result: Sync.RotationResult?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Rotate vault key")
            Text(result == nil ? String(localized: "Replace your vault key and recovery code") : String(localized: "Save your new recovery code"))
                .font(.plex(24, .semibold)).foregroundStyle(Ink.text)
            if let result {
                Text(result.recoveryCode).font(.mono(18, .medium)).foregroundStyle(Ink.amber).textSelection(.enabled)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6))
                Text("Write this code down and keep it offline. Your previous recovery code no longer opens the current vault.")
                    .font(.plex(14)).foregroundStyle(Ink.mid)
                Button("I saved the new code", action: done).buttonStyle(InkButtonStyle(kind: .primary))
            } else {
                Text("This creates a new vault key and recovery code. Other phones, Macs, and Chrome must rejoin or relink. Old offline copies and server backups may still contain earlier passwords.")
                    .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                SecureField("Current master password", text: $master)
                    .textFieldStyle(.plain).font(.mono(16)).foregroundStyle(Ink.text)
                    .padding(.horizontal, 14).frame(height: 48)
                    .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6))
                if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
                HStack(spacing: 8) {
                    Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary))
                    Button(working ? "Rotating..." : String(localized: "Rotate key and code")) {
                        working = true; error = nil
                        Task {
                            do { result = try await sync.rotate(master: master); master = "" }
                            catch { self.error = error.localizedDescription }
                            working = false
                        }
                    }
                    .buttonStyle(InkButtonStyle(kind: .primary)).disabled(working || master.isEmpty)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20).frame(minWidth: 380)
        .background(Ink.bg).vaultAppearance()
        .interactiveDismissDisabled(result != nil)
    }
}

struct JoinVaultView: View {
    @EnvironmentObject var store: VaultStore
    var sync: Sync?
    var done: () -> Void
    @State private var code = ""
    @State private var recovery = ""
    @State private var master = ""
    @State private var working = false
    @State private var error: String?
    @State private var scanning = false
    @State private var stepText = ""
    /// What the server handed over, waiting for the person to confirm it is their latest copy.
    @State private var preview: Sync.JoinPreview?

    var body: some View {
        if let preview { confirm(preview) } else { form }
    }

    /// With only the recovery code, Vault cannot tell by itself whether this is the newest copy.
    /// The date and device come from inside the sealed vault, so the person can judge.
    private func confirm(_ p: Sync.JoinPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Check your vault")
            Text("Is this your latest vault?").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
            VStack(alignment: .leading, spacing: 8) {
                fact("Last changed", p.lastChange.map { "\($0.formatted(date: .abbreviated, time: .shortened)) (\($0.formatted(.relative(presentation: .named))))" } ?? "Unknown")
                if let d = p.lastDevice { fact("Last used on", d) }
                fact("Items", "\(p.itemCount)")
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.panel, in: RoundedRectangle(cornerRadius: 8)).controlBorder(8)
            Text("Joining with only the recovery code, Vault cannot check by itself that this is the newest copy. If you added or changed passwords after this date, tap Cancel: the sync server may be showing an older copy. Instead, link this device from one you already use (Settings, Link a Mac or Browser).")
                .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack(spacing: 8) {
                Button("Cancel") { preview = nil; master = ""; recovery = ""; done() }.buttonStyle(InkButtonStyle(kind: .secondary))
                Button(working ? (stepText.isEmpty ? "Joining" : stepText) : "This Is My Latest Vault") { finish(p) }
                    .buttonStyle(InkButtonStyle(kind: .primary)).disabled(working)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(minWidth: 380)
        .background(Ink.bg)
        .vaultAppearance()
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Eyebrow(label)
            Text(value).font(.plex(16)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Join a vault")
            Text("Use the same vault on this device.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
            Text("Scan the QR code or type the sync code shown in Settings on your other device. Enter the recovery code saved when you set up Vault, then choose a master password for this device. Anything already on this device is merged in.")
                .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            #if os(iOS) && VAULT_APP
            Button("Scan QR code from your other device") { scanning = true }
                .buttonStyle(InkButtonStyle(kind: .accentOutline))
            #endif
            field("Sync code", $code, secure: false)
            field("Saved recovery code", $recovery, secure: true)
            field("Master password for this device", $master, secure: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack(spacing: 8) {
                Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary))
                Button(working ? (stepText.isEmpty ? "Joining" : stepText) : "Join") { join() }.buttonStyle(InkButtonStyle(kind: .primary))
                    .disabled(working || master.isEmpty || recovery.isEmpty || code.filter(\.isHexDigit).count != 32)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(minWidth: 380)
        .background(Ink.bg)
        .vaultAppearance()
        #if os(iOS) && VAULT_APP
        .dismissesKeyboard()
        #endif
        #if os(iOS) && VAULT_APP
        .fullScreenCover(isPresented: $scanning) {
            QRScannerView(title: "Scan sync QR code", hint: "On your other device, open Vault Settings and turn on Sync to show its QR code.",
                          accept: { JoinLink.code(from: $0) != nil },
                          explain: { DeviceLink.parse($0) != nil || ChromeLink.parse($0) != nil
                              ? "That is a link code from a Mac or Chrome. Close this, then in Settings choose Link a Mac or Browser." : nil }) { s in
                scanning = false
                if let s, let c = JoinLink.code(from: s) { code = c }
            }
        }
        #endif
    }

    private func field(_ label: String, _ text: Binding<String>, secure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(label)
            Group { if secure { SecureField("", text: text) } else { TextField("", text: text) } }
                .textFieldStyle(.plain).font(.mono(16)).foregroundStyle(Ink.text).autocorrectionDisabled()
                .padding(.horizontal, 14).frame(height: 48)
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).controlBorder(6)
                .accessibilityLabel(LocalizedStringKey(label))
        }
    }

    private func join() {
        working = true; error = nil
        let rc = recovery
        Task {
            do { preview = try await Sync.prepareJoin(code: code, recoveryCode: rc) { stepText = $0 } }
            catch { self.error = error.localizedDescription }
            working = false; stepText = ""
        }
    }

    private func finish(_ p: Sync.JoinPreview) {
        working = true; error = nil
        let pw = master, rc = recovery
        Task {
            do {
                try await Sync.finishJoin(p, recoveryCode: rc, master: pw, store: store, useBiometrics: true) { stepText = $0 }
                sync?.setEnabled(true)
                master = ""; recovery = ""; preview = nil
                done()
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

/// Shows the last transfer steps (no secrets), only when there are any.
struct TransferTrace: View {
    @ObservedObject var inbox = ExchangeInbox.shared
    var body: some View {
        if !inbox.trace.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("Last transfer from another app")
                ForEach(Array(inbox.trace.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.mono(11)).foregroundStyle(Ink.mid).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }
}

/// Last AutoFill request as iOS described it (site or app names only).
struct AutoFillTraceView: View {
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow("Last AutoFill request")
            Panel {
                Text(text.isEmpty ? "Nothing yet. Tap a password box in any app, open Vault, then come back here." : text)
                    .font(.mono(12)).foregroundStyle(Ink.mid).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        }
        .padding(.top, 12)
        .onAppear(perform: reload)
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in reload() }
        #endif
    }
    private func reload() { text = (try? VaultKeychain.read("afTrace")).flatMap { String(data: $0, encoding: .utf8) } ?? "" }
}

#if os(iOS) && VAULT_APP
import LocalAuthentication

/// Scan the QR code shown by a Mac setting up Vault or by the Vault Chrome extension.
/// Mac: both screens show the same match number; after They Match and Face ID the vault is sealed to
/// the Mac. Nothing is typed. Chrome: type the check code from the popup, then the popup takes the
/// confirmation code shown here.
struct LinkChromeView: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject var sync: Sync
    /// Owned by the Settings screen, so a redraw of Settings (a sync finishing, the step log) can never
    /// reset what was scanned.
    @ObservedObject var flow: LinkFlow
    var done: () -> Void

    var body: some View {
        if let m = flow.macRequest {
            macView(m)
        } else if flow.request != nil {
            chromeView
        } else {
            QRScannerView(title: "Scan the QR code",
                          hint: "On your Mac, choose Link with iPhone. In Chrome, click the Vault button, then Link with iPhone. Point the camera at the code.",
                          accept: { ChromeLink.parse($0) != nil || DeviceLink.parse($0) != nil },
                          explain: { s in
                              if JoinLink.code(from: s) != nil { return "That is a sync code. On your Mac, choose Link with iPhone to show a link code." }
                              if s.lowercased().hasPrefix(DeviceLink.oldPrefix) { return "That Mac has an older Vault. Update Vault on the Mac, then scan again." }
                              if s.lowercased().hasPrefix(DeviceLink.prefix) { return "This Mac code did not read cleanly. On the Mac, click Start Again, then scan the new code." }
                              return nil
                          },
                          alternative: nil) { s in
                if let s, let r = DeviceLink.parse(s) { LinkTrace.add(r.kind == .chrome ? String(localized: "Chrome code accepted") : String(localized: "Mac code accepted")); flow.startMac(r, deviceName: UIDevice.current.name) }
                else if let s, let r = ChromeLink.parse(s) { LinkTrace.add("Chrome code accepted"); flow.request = r }
                else { done() }
            }
        }
    }

    // MARK: Mac

    private func macView(_ m: DeviceLink.Request) -> some View {
        let chrome = m.kind == .chrome
        let other = chrome ? "Chrome" : "your Mac"
        return VStack(alignment: .leading, spacing: 0) {
            HStack { Eyebrow(chrome ? String(localized: "Link Chrome") : String(localized: "Link a Mac")); Spacer(); CapsButton("Close", color: Ink.text, action: done) }
            Spacer()
            Text(flow.sentToMac ? (chrome ? String(localized: "Finish in Chrome") : String(localized: "Finish on your Mac")) : (chrome ? String(localized: "Link Chrome?") : String(localized: "Link \"\(m.name)\"?")))
                .font(.plex(30, .semibold, relativeTo: .largeTitle)).foregroundStyle(Ink.text)
                .fixedSize(horizontal: false, vertical: true)
            if let n = flow.number {
                Text(flow.sentToMac ? (chrome ? "Click They Match in the Vault popup in Chrome. Chrome then unlocks with your master password."
                                              : "Click They Match on your Mac. It unlocks with your master password and Touch ID.")
                                    : "Check that \(other) shows the same number.")
                    .font(.plex(16)).foregroundStyle(Ink.mid).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
                Text(n).font(.mono(44, .medium)).tracking(4).foregroundStyle(Ink.amber).padding(.top, 20)
                    .accessibilityLabel("Match number \(n)").accessibilityIdentifier("matchNumber")
                if !flow.sentToMac {
                    Text("Only tap They Match if the numbers are the same. If they differ, tap Cancel.")
                        .font(.plex(14)).foregroundStyle(Ink.muted).padding(.top, 14).fixedSize(horizontal: false, vertical: true)
                }
            } else if flow.error == nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Connecting to \(other)").font(.plex(16)).foregroundStyle(Ink.mid)
                }
                .padding(.top, 14)
            }
            if let error = flow.error {
                Text(error).font(.plex(14)).foregroundStyle(Ink.red).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("linkError")
            }
            Spacer()
            if flow.sentToMac {
                Button("Done", action: done).buttonStyle(InkButtonStyle(kind: .primary, height: 52))
            } else {
                if flow.number != nil {
                    Button(flow.working ? "Linking..." : String(localized: "They Match, Link with \(VaultCrypto.biometryName())")) { linkMac() }
                        .buttonStyle(InkButtonStyle(kind: .primary, height: 52)).disabled(flow.working)
                }
                Button("Cancel") { flow.cancel(); done() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 52)).padding(.top, 10)
            }
        }
        .padding(16)
        .background(Ink.bg.ignoresSafeArea())
        .vaultAppearance()
    }

    private func authenticate(_ reason: String) async throws {
        let ctx = LAContext()
        let policy: LAPolicy = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        guard try await ctx.evaluatePolicy(policy, localizedReason: reason) else { throw VaultError.cancelled }
    }

    /// Makes sure the Mac will find the vault on the sync server. Waits out a sync already running and
    /// tries twice. Enough if the server already holds this vault, even when the last sync did not finish.
    private func vaultOnServer() async throws {
        if !sync.enabled { LinkTrace.add("Turning on sync"); sync.setEnabled(true) }
        for attempt in 0..<2 {
            await sync.syncAndWait()
            LinkTrace.add("Sync try \(attempt + 1): \(sync.status)")
            if sync.state == .synced { return }
            if let k = store.syncKey, (try? await Sync.getRemote(id: Sync.vaultID(k), token: Sync.token(k))) != nil {
                LinkTrace.add("Vault already on the server"); return
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw DeviceLink.LinkError.notSynced(sync.status)
    }

    private func linkMac() {
        guard let sender = flow.sender else { return }
        flow.working = true; flow.error = nil
        Task {
            do {
                try await authenticate(flow.macRequest?.kind == .chrome ? "link Chrome to your vault" : "link your Mac to your vault")
                LinkTrace.add("Face ID passed")
                try await vaultOnServer()
                try await sender.send(store: store, deviceName: UIDevice.current.name)
                LinkTrace.add(flow.macRequest?.kind == .chrome ? String(localized: "Sent to Chrome") : String(localized: "Sent to the Mac"))
                flow.sentToMac = true
            } catch VaultError.cancelled { LinkTrace.add("Face ID cancelled")
            } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel { LinkTrace.add("Face ID cancelled")
            } catch { LinkTrace.add("Link failed: \(error.localizedDescription)"); flow.error = error.localizedDescription }
            flow.working = false
        }
    }

    // MARK: Chrome

    private var chromeView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Eyebrow("Link Chrome"); Spacer(); CapsButton("Close", color: Ink.text, action: done) }
            Spacer()
            Text(flow.confirmationCode == nil ? String(localized: "Link Chrome to your vault?") : String(localized: "Confirm in Chrome"))
                .font(.plex(30, .semibold, relativeTo: .largeTitle)).foregroundStyle(Ink.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(flow.confirmationCode != nil
                 ? "Type this code into the Vault popup in Chrome. Chrome will not link until you enter it there."
                 : "Chrome gets its own end-to-end encrypted copy of your logins and keeps it in sync. The sync server never sees your passwords.")
                .font(.plex(16)).foregroundStyle(Ink.mid).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
            if let confirmationCode = flow.confirmationCode {
                Text(confirmationCode).font(.mono(32, .medium)).foregroundStyle(Ink.amber)
                    .tracking(3).padding(.top, 20).accessibilityLabel("Confirmation code \(confirmationCode)")
            } else {
                Text("Type the check code shown beside the QR in the Vault Chrome extension popup. Never use a code shown by a website.")
                    .font(.plex(14)).foregroundStyle(Ink.amber).padding(.top, 14).fixedSize(horizontal: false, vertical: true)
                TextField("Code from Chrome", text: $flow.browserCode)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Check code shown in Vault Chrome extension")
                    .padding(.top, 16)
                Text("\(flow.browserCode.filter(\.isHexDigit).count) of 16 characters. Dashes are optional.")
                    .font(.plex(13)).foregroundStyle(Ink.muted).padding(.top, 6)
            }
            if let error = flow.error { Text(error).font(.plex(14)).foregroundStyle(Ink.red).padding(.top, 12) }
            Spacer()
            if flow.confirmationCode != nil {
                Button("Done", action: done).buttonStyle(InkButtonStyle(kind: .primary, height: 52))
            } else {
                Button(flow.working ? "Linking..." : String(localized: "Link with \(VaultCrypto.biometryName())")) { linkChrome() }
                    .buttonStyle(InkButtonStyle(kind: .primary, height: 52)).disabled(flow.working || flow.browserCode.filter(\.isHexDigit).count != 16)
                Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary, height: 52)).padding(.top, 10)
            }
        }
        .padding(16)
        .background(Ink.bg.ignoresSafeArea())
        .vaultAppearance()
    }

    private func linkChrome() {
        guard let r = flow.request else { return }
        guard flow.browserCode.uppercased().filter(\.isHexDigit) == ChromeLink.browserCode(r).filter(\.isHexDigit) else {
            LinkTrace.add("Check code did not match")
            flow.error = ChromeLink.LinkError.browserCode.localizedDescription; return
        }
        flow.working = true; flow.error = nil
        Task {
            do {
                try await authenticate("link Chrome to your vault")
                await sync.syncAndWait()
                flow.confirmationCode = try await ChromeLink.send(r, browserCode: flow.browserCode, store: store, deviceName: Sync.thisDevice.platform)
            } catch VaultError.cancelled { LinkTrace.add("Face ID cancelled")
            } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel { LinkTrace.add("Face ID cancelled")
            } catch { LinkTrace.add("Link failed: \(error.localizedDescription)"); flow.error = error.localizedDescription }
            flow.working = false
        }
    }
}
#endif

/// Your own sync server. Only while sync is off, so a vault never ends up split across two servers.
struct SyncServerField: View {
    @ObservedObject var sync: Sync
    @State private var text = UserDefaults.standard.string(forKey: Sync.customServerKey) ?? ""
    @State private var note: String?
    @State private var signup = UserDefaults.standard.string(forKey: Sync.signupCodeKey) ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Sync server", text: $text, prompt: Text("Built-in server").foregroundStyle(Ink.muted))
                #if os(iOS)
                .keyboardType(.URL).textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .foregroundStyle(Ink.text)
                .onSubmit(save)
                .disabled(sync.enabled)
            if !text.isEmpty {
                SecureField("Sign-up code", text: $signup, prompt: Text("Sign-up code, if your server asks").foregroundStyle(Ink.muted))
                    .autocorrectionDisabled()
                    .foregroundStyle(Ink.text)
                    .onSubmit(save)
                    .disabled(sync.enabled)
            }
            if !text.isEmpty || UserDefaults.standard.string(forKey: Sync.customServerKey) != nil { HStack {
                Button(text.isEmpty ? String(localized: "Use Built-in Server") : String(localized: "Save Server"), action: save).disabled(sync.enabled)
                    .foregroundStyle(Ink.amber)
                Spacer()
            } }
            Text(note ?? (sync.enabled ? String(localized: "Turn sync off to change the server.") : String(localized: "Run your own copy of Vault's sync server (it is in the source code) and enter its https address. Set the same server on every device. Takes effect the next time Vault opens.")))
                .font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func save() {
        let code = signup.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty || text.trimmingCharacters(in: .whitespaces).isEmpty { UserDefaults.standard.removeObject(forKey: Sync.signupCodeKey) }
        else { UserDefaults.standard.set(code, forKey: Sync.signupCodeKey) }
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            signup = ""
            UserDefaults.standard.removeObject(forKey: Sync.customServerKey)
            note = String(localized: "Vault will use its built-in server the next time it opens.")
            return
        }
        guard let url = Sync.customServer(text) else { note = String(localized: "That address can't be used. It must start with https:// and name a server."); return }
        UserDefaults.standard.set(url.absoluteString, forKey: Sync.customServerKey)
        text = url.absoluteString
        note = String(localized: "Saved. Quit and reopen Vault to start using it.")
    }
}
