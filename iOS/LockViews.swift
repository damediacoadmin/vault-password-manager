import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: VaultStore
    var body: some View {
        Group {
            switch store.state {
            case .empty: SetupView()
            case .locked: UnlockView()
            case .unlocked: MainTabs()
            }
        }
        .background(Ink.bg.ignoresSafeArea())
        // Breach results live only while the vault is open, as before.
        .onChange(of: store.state) { _, s in if s != .unlocked { BreachState.shared.clear() } }
    }
}

/// Centred, width-limited column that scrolls when the screen is short (the iPhone Duo outer screen)
/// and fills the height when there's room.
struct GateLayout<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 0) { content }
                .frame(maxWidth: 420)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical, alignment: .center) { h, _ in h }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Ink.bg.ignoresSafeArea())
    }
}

/// Secure field in Vault's grouped look.
struct GateField: View {
    let prompt: String
    @Binding var text: String
    var content: UITextContentType = .password
    var body: some View {
        SecureField("", text: $text, prompt: Text(prompt).foregroundStyle(Ink.muted))
            .textContentType(content)
            .foregroundStyle(Ink.text)
            .padding(.horizontal, 16).frame(minHeight: 52)
            .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct UnlockView: View {
    @EnvironmentObject var store: VaultStore
    @ObservedObject private var inbox = ExchangeInbox.shared
    @State private var usePassword = false
    @State private var master = ""
    @State private var error: String?
    @State private var showRecovery = false
    @State private var code = ""
    @State private var triedAuto = false
    @State private var failures = 0
    /// True on short screens (the closed iPhone Duo), where the mark makes way for the keyboard.
    @State private var short = false
    @FocusState private var focused: Bool

    var body: some View {
        GateLayout {
            Spacer(minLength: 12)
            DialMark().frame(width: focused && short ? 40 : 76, height: focused && short ? 40 : 76)
            Text("Vault is locked").font(.title.weight(.semibold)).foregroundStyle(Ink.text)
                .multilineTextAlignment(.center).padding(.top, focused && short ? 10 : 20)
            Text("Your logins, cards and notes are sealed on this iPhone.")
                .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill").font(.subheadline).foregroundStyle(Ink.red)
                    .multilineTextAlignment(.center).padding(.top, 14)
            }
            if inbox.token != nil {
                Label("Items are waiting to move in from another app. Unlock to receive them.", systemImage: "tray.and.arrow.down.fill")
                    .font(.subheadline).foregroundStyle(Ink.amber).padding(.top, 14)
            }
            Spacer(minLength: 24)
            if usePassword || !store.hasBiometrics {
                VStack(spacing: 12) {
                    GateField(prompt: "Master password", text: $master)
                        .focused($focused).submitLabel(.go).onSubmit(unlockWithPassword)
                    Button("Unlock", action: unlockWithPassword)
                        .buttonStyle(InkButtonStyle(kind: .primary)).disabled(master.isEmpty)
                    Button("Forgot Master Password?") { showRecovery = true }
                        .font(.subheadline).foregroundStyle(Ink.mid).frame(minHeight: 44)
                }
                .onAppear { focused = true }
            } else {
                VStack(spacing: 6) {
                    Button(action: unlockWithBiometrics) {
                        Label("Unlock with \(VaultCrypto.biometryName())",
                              systemImage: VaultCrypto.biometryName() == "Touch ID" ? "touchid" : "faceid")
                    }
                    .buttonStyle(InkButtonStyle(kind: .primary))
                    Button("Use Master Password") { withAnimation(.snappy) { usePassword = true } }
                        .font(.body).foregroundStyle(Ink.amber).frame(minHeight: 44)
                }
            }
            Text("Encrypted on this iPhone · Locks \(lockText)")
                .font(.caption).foregroundStyle(Ink.muted).padding(.top, 16)
        }
        .background(GeometryReader { g in
            Color.clear.onAppear { short = g.size.height < 760 }.onChange(of: g.size.height) { _, h in short = h < 760 }
        }.ignoresSafeArea(.keyboard))
        .animation(.easeOut(duration: 0.2), value: focused)
        .sensoryFeedback(.error, trigger: failures)
        .onAppear {
            if !triedAuto, store.hasBiometrics { triedAuto = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: unlockWithBiometrics) }
        }
        .alert("Unlock with recovery code", isPresented: $showRecovery) {
            TextField("XXXXX-XXXXX-...", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Unlock") {
                do { try store.unlock(recoveryCode: code) } catch { self.error = error.localizedDescription; failures += 1 }
                code = ""
            }
            Button("Cancel", role: .cancel) { code = "" }
        } message: { Text("Enter the code from your Recovery Kit, then set a new master password in Settings.") }
    }

    private var lockText: String {
        let s = VaultStore.autoLockSeconds
        return s == 0 ? "right away" : s < 60 ? "after \(s) seconds" : s == 60 ? "after 1 minute" : s % 3600 == 0 ? "after \(s / 3600) hour\(s == 3600 ? "" : "s")" : "after \(s / 60) minutes"
    }

    private func unlockWithPassword() {
        let pw = master
        master = ""
        do { try store.unlock(master: pw); error = nil } catch { self.error = error.localizedDescription; failures += 1 }
    }

    private func unlockWithBiometrics() {
        do { try store.unlockWithBiometrics(); error = nil }
        catch VaultError.cancelled { }
        catch { self.error = error.localizedDescription }
    }
}

struct SetupView: View {
    @EnvironmentObject var store: VaultStore
    @State private var master = ""
    @State private var confirm = ""
    @State private var useBio = true
    @State private var code: String?
    @State private var error: String?
    @State private var working = false
    @State private var joining = false

    private var ready: Bool { master.count >= 12 && master == confirm && !working }

    var body: some View {
        if let code {
            RecoveryKitView(code: code) { store.finishSetup() }
        } else {
            GateLayout {
                Spacer(minLength: 8)
                DialMark().frame(width: 64, height: 64)
                Text("Create your vault").font(.title.weight(.semibold)).foregroundStyle(Ink.text)
                    .multilineTextAlignment(.center).padding(.top, 18)
                Text("Pick a master password only you know. Five random words works well. Nobody can reset it for you.")
                    .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                VStack(spacing: 10) {
                    GateField(prompt: "Master password", text: $master, content: .newPassword)
                    GateField(prompt: "Type it again", text: $confirm, content: .newPassword)
                }
                .padding(.top, 24)
                strengthLine.padding(.top, 8)
                if VaultCrypto.biometryAvailable {
                    InkToggle(isOn: $useBio, label: "Unlock with \(VaultCrypto.biometryName())")
                        .padding(.horizontal, 16).frame(minHeight: 52)
                        .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.top, 12)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle.fill").font(.subheadline).foregroundStyle(Ink.red).padding(.top, 12)
                }
                Spacer(minLength: 24)
                Button(working ? "Creating..." : "Create Vault", action: create)
                    .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!ready)
                Button("Already use Vault on your Mac? Join it") { joining = true }
                    .font(.subheadline).foregroundStyle(Ink.amber).frame(minHeight: 44).padding(.top, 6)
            }
            .dismissesKeyboard()
            .sheet(isPresented: $joining) { JoinVaultView(sync: nil) { joining = false } }
        }
    }

    @ViewBuilder private var strengthLine: some View {
        HStack(spacing: 6) {
            Spacer()
            if master.isEmpty {
                Text("12 characters minimum")
            } else {
                Image(systemName: master.count >= 12 ? "checkmark.circle.fill" : "circle")
                Text("\(PasswordGenerator.strength(master).rawValue.capitalized) · \(Int(PasswordGenerator.entropy(master))) bits")
                if master.count < 12 { Text("· needs \(12 - master.count) more") }
                else if !confirm.isEmpty && confirm != master { Text("· doesn't match yet") }
            }
            Spacer()
        }
        .font(.footnote)
        .foregroundStyle(!master.isEmpty && master.count < 12 ? Ink.amber : Ink.muted)
        .padding(.horizontal, 4)
    }

    private func create() {
        working = true
        let pw = master
        DispatchQueue.main.async {
            do { code = try store.create(master: pw, useBiometrics: useBio); master = ""; confirm = "" }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

struct RecoveryKitView: View {
    let code: String
    var done: () -> Void
    @State private var saved = false

    var body: some View {
        GateLayout {
            Spacer(minLength: 8)
            Image(systemName: "key.viewfinder").font(.system(size: 44, weight: .light)).foregroundStyle(Ink.amber)
            Text("Write this down").font(.title.weight(.semibold)).foregroundStyle(Ink.text).padding(.top, 16)
            Text("If you forget your master password, this code is the only way back in. Keep it on paper, somewhere safe. Vault will not show it again.")
                .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(code.split(separator: "-").map(String.init), id: \.self) { g in
                    Text(g).font(.mono(24, .medium, relativeTo: .title2)).tracking(5).foregroundStyle(Ink.amber)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(Ink.amberFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Ink.amberLine))
            .textSelection(.enabled)
            .accessibilityLabel("Recovery code \(code)")
            .padding(.top, 20)
            ShareLink(item: "Vault Recovery Kit\n\nRecovery code: \(code)\n\nKeep this on paper, offline.") {
                Label("Print or Save", systemImage: "printer")
            }
            .buttonStyle(InkButtonStyle(kind: .secondary)).padding(.top, 12)
            Spacer(minLength: 20)
            InkToggle(isOn: $saved, label: "I wrote it down")
                .padding(.horizontal, 16).frame(minHeight: 52)
                .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Button("Open My Vault", action: done)
                .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!saved).padding(.top, 12)
        }
        .dismissesKeyboard()
    }
}
