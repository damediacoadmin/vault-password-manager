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
                                Text("Link Chrome").font(.plex(15)).foregroundStyle(Ink.text)
                                Text("Scan the QR code in the Vault Chrome extension").font(.plex(12)).foregroundStyle(Ink.muted)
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
                                    Text(deleting ? "Deleting synced copy..." : "Delete synced copy").font(.plex(15)).foregroundStyle(Ink.red)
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
        .sheet(isPresented: $joining) { JoinVaultView(sync: sync) { joining = false } }
        .sheet(isPresented: $rotating) { RotateVaultView(sync: sync) { rotating = false } }
        #if os(iOS) && VAULT_APP
        .fullScreenCover(isPresented: $linkingChrome) { LinkChromeView(sync: sync) { linkingChrome = false } }
        #endif
    }

    private func deviceRow(_ d: SyncedDevice, me: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: d.platform == "Mac" ? "laptopcomputer" : d.platform == "Chrome" ? "globe" : "iphone").foregroundStyle(Ink.mid).frame(width: 20)
            Text(me ? "\(d.name) (this device)" : d.name).font(.plex(14)).foregroundStyle(Ink.text)
            Spacer()
            Text(me ? "now" : d.lastSeen.formatted(.relative(presentation: .named))).font(.mono(12)).foregroundStyle(Ink.muted)
        }
    }
}

#if os(iOS)
/// iPhone Settings version of SyncPanel, as native form sections. Same actions and confirmations.
struct SyncSections: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject var sync: Sync
    @State private var joining = false
    @State private var linkingChrome = false
    @State private var rotating = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteNote: String?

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
        Section("Devices and Keys") {
            #if VAULT_APP
            navRow("Link Chrome", "Scan the QR code in the Vault Chrome extension") { linkingChrome = true }
            #endif
            navRow("Join a Vault from Another Device", nil) { joining = true }
            navRow("Rotate Vault Key and Recovery Code", "Disconnects old devices and replaces the saved recovery code") { rotating = true }
            if sync.enabled && Sync.configured {
                Button { confirmDelete = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(deleting ? "Deleting Synced Copy..." : "Delete Synced Copy").foregroundStyle(Ink.red)
                        Text("Removes your encrypted vault from the sync server").font(.footnote).foregroundStyle(Ink.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(deleting)
                .listRowBackground(Ink.row)
            }
            if let deleteNote { Text(deleteNote).font(.footnote).foregroundStyle(Ink.mid).listRowBackground(Ink.row) }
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
        .sheet(isPresented: $joining) { JoinVaultView(sync: sync) { joining = false } }
        .sheet(isPresented: $rotating) { RotateVaultView(sync: sync) { rotating = false } }
        #if VAULT_APP
        .fullScreenCover(isPresented: $linkingChrome) { LinkChromeView(sync: sync) { linkingChrome = false } }
        #endif
    }

    private func navRow(_ title: String, _ detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Ink.text)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Ink.muted) }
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
            Image(systemName: d.platform == "Mac" ? "laptopcomputer" : d.platform == "Chrome" ? "globe" : "iphone")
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
            Text(result == nil ? "Replace your vault key and recovery code" : "Save your new recovery code")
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
                    Button(working ? "Rotating..." : "Rotate key and code") {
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
        .background(Ink.bg).preferredColorScheme(.dark)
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

    var body: some View {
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
        .preferredColorScheme(.dark)
        #if os(iOS) && VAULT_APP
        .dismissesKeyboard()
        #endif
        #if os(iOS) && VAULT_APP
        .fullScreenCover(isPresented: $scanning) {
            QRScannerView(title: "Scan sync QR code", hint: "On your other device, open Vault Settings and turn on Sync to show its QR code.",
                          accept: { JoinLink.code(from: $0) != nil }) { s in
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
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.line))
        }
    }

    private func join() {
        working = true; error = nil
        let pw = master, rc = recovery
        Task {
            do {
                try await Sync.join(code: code, recoveryCode: rc, master: pw, store: store, useBiometrics: true) { stepText = $0 }
                sync?.setEnabled(true)
                master = ""; recovery = ""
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

/// Scan the QR code the Chrome extension shows, confirm with Face ID, and hand Chrome the key.
struct LinkChromeView: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject var sync: Sync
    var done: () -> Void
    @State private var request: ChromeLink.Request?
    @State private var working = false
    @State private var browserCode = ""
    @State private var confirmationCode: String?
    @State private var error: String?

    var body: some View {
        if let request {
            VStack(alignment: .leading, spacing: 0) {
                HStack { Eyebrow("Link Chrome"); Spacer(); CapsButton("Close", color: Ink.text, action: done) }
                Spacer()
                Text(confirmationCode == nil ? "Link Chrome to your vault?" : "Confirm in Chrome")
                    .font(.plex(30, .semibold, relativeTo: .largeTitle)).foregroundStyle(Ink.text)
                Text(confirmationCode == nil
                     ? "Chrome gets its own end-to-end encrypted copy of your logins and keeps it in sync. The sync server never sees your passwords."
                     : "Type this code into the Vault popup in Chrome. Chrome will not link until you enter it there.")
                    .font(.plex(16)).foregroundStyle(Ink.mid).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
                if let confirmationCode {
                    Text(confirmationCode).font(.mono(32, .medium)).foregroundStyle(Ink.amber)
                        .tracking(3).padding(.top, 20).accessibilityLabel("Chrome confirmation code \(confirmationCode)")
                } else {
                    Text("Type the check code shown beside the QR in the Vault Chrome extension popup. Never use a code shown by a website.")
                        .font(.plex(14)).foregroundStyle(Ink.amber).padding(.top, 14).fixedSize(horizontal: false, vertical: true)
                    TextField("Code from Chrome", text: $browserCode)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Check code shown in Vault Chrome extension")
                        .padding(.top, 16)
                }
                if let error { Text(error).font(.plex(14)).foregroundStyle(Ink.red).padding(.top, 12) }
                Spacer()
                if confirmationCode != nil {
                    Button("Done", action: done).buttonStyle(InkButtonStyle(kind: .primary, height: 52))
                } else {
                    Button(working ? "Linking..." : "Link with \(VaultCrypto.biometryName())") { link(request) }
                        .buttonStyle(InkButtonStyle(kind: .primary, height: 52)).disabled(working || browserCode.filter(\.isHexDigit).count != 16)
                    Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary, height: 52)).padding(.top, 10)
                }
            }
            .padding(16)
            .background(Ink.bg.ignoresSafeArea())
            .preferredColorScheme(.dark)
        } else {
            QRScannerView(title: "Scan Chrome's QR code",
                          hint: "In Chrome, click the Vault button, then Link with iPhone. Point the camera at the code.",
                          accept: { ChromeLink.parse($0) != nil }) { s in
                if let s, let r = ChromeLink.parse(s) { request = r } else { done() }
            }
        }
    }

    private func link(_ r: ChromeLink.Request) {
        guard browserCode.uppercased().filter(\.isHexDigit) == ChromeLink.browserCode(r).filter(\.isHexDigit)
        else { error = ChromeLink.LinkError.browserCode.localizedDescription; return }
        working = true; error = nil
        Task {
            do {
                let ctx = LAContext()
                let policy: LAPolicy = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
                    ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
                guard try await ctx.evaluatePolicy(policy, localizedReason: "link Chrome to your vault") else { throw VaultError.cancelled }
                await sync.syncNow()
                confirmationCode = try await ChromeLink.send(r, browserCode: browserCode, store: store, deviceName: "iPhone")
            } catch VaultError.cancelled {
            } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}
#endif
