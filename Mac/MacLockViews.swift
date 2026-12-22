import SwiftUI
import UniformTypeIdentifiers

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
                    .accessibilityLabel("Master password")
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
                        .disabled(!PasswordGenerator.masterOK(master) || master != confirm || working)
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
            else if new.count >= 12, let p = PasswordGenerator.masterProblem(new) { Text(p).font(.plex(12)).foregroundStyle(Ink.amber) }
            else { Text("At least 12 characters. Five random words works well. A browser linked to this vault will then ask you to scan its QR code once instead of taking the old password.").font(.plex(12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true) }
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
                .disabled(current.isEmpty || !PasswordGenerator.masterOK(new) || new != confirm || working)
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
                if !master.isEmpty { Eyebrow("\(PasswordGenerator.strength(master).rawValue) · \(Int(PasswordGenerator.entropy(master))) bits · " + (PasswordGenerator.masterProblem(master) ?? "Good")) }
                if VaultCrypto.biometryAvailable { InkToggle(isOn: $useBio, label: "Unlock with Touch ID") }
                if let error { Text(error).font(.plex(14)).foregroundStyle(Ink.red) }
                Button("Create Vault") {
                    do { code = try store.create(master: master, useBiometrics: useBio); master = ""; confirm = "" }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!PasswordGenerator.masterOK(master) || master != confirm)
                Button("Already use Vault on your iPhone? Link this Mac") { joining = true }.buttonStyle(.plain).font(.plex(14)).foregroundStyle(Ink.amber)
                MacRestoreOnSetup()
            }
        }
        .padding(32).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $joining) { MacLinkView(sync: sync) { joining = false } }
    }
}
