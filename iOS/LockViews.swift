import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject var store: VaultStore
    var body: some View {
        Group {
            switch store.state {
            case .empty: SetupView()
            case .locked: UnlockView()
            case .unlocked:
                if store.needsNewMaster { RecoveryResetView() } else { MainTabs() }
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
        // At least one screen tall (so the buttons sit at the bottom), and taller when the text is
        // large: then the screen scrolls instead of cutting text off.
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) { content }
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Ink.bg.ignoresSafeArea())
    }
}

/// Secure field in Vault's grouped look.
struct GateField: View {
    let prompt: String
    @Binding var text: String
    var content: UITextContentType = .password
    var body: some View {
        SecureField("", text: $text, prompt: Text(LocalizedStringKey(prompt)).foregroundStyle(Ink.muted))
            .textContentType(content)
            .foregroundStyle(Ink.text)
            .padding(.horizontal, 16).frame(minHeight: 52)
            .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .controlBorder(14)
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
    /// True while the master password is being stretched (real work, off the main thread).
    @State private var opening = false
    /// True on short screens (the closed iPhone Duo), where the mark makes way for the keyboard.
    @State private var short = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GateLayout {
            SpecBar(left: "VAULT", right: opening ? String(localized: "Opening").uppercased() : String(localized: "Encrypted").uppercased())
            DialMark(progress: opening ? 1 : 0, lit: Ink.amber, weight: 0.04)
                .frame(width: focused && short ? 88 : short ? 120 : 176, height: focused && short ? 88 : short ? 120 : 176)
                .padding(.top, 12)
                .rotationEffect(.degrees(opening && !reduceMotion ? 360 : 0))
                .animation(reduceMotion ? nil : opening ? .linear(duration: 1.1).repeatForever(autoreverses: false) : .default, value: opening)
            Text(opening ? String(localized: "Opening your vault") : String(localized: "Vault is locked")).font(.title.weight(.bold)).foregroundStyle(Ink.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, focused && short ? 14 : 28)
            if !(focused && short) || opening {
                Text(opening ? "Stretching your master password, \(VaultCrypto.defaultIterations.formatted()) rounds."
                             : "Logins, passkeys, cards and notes, sealed on this \(Device.word).")
                    .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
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
                        .focused($focused).submitLabel(.go).onSubmit(unlockWithPassword).disabled(opening)
                    Button("Unlock", action: unlockWithPassword)
                        .buttonStyle(InkButtonStyle(kind: .primary)).disabled(master.isEmpty || opening)
                    Button("Forgot your master password?") { showRecovery = true }
                        .font(.subheadline).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle())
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
                        .font(.body).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle())
                }
            }
            if !(focused && short) {
                SpecStrip(items: ["THIS DEVICE ONLY", "LOCKS \(lockText.uppercased())"])
                    .padding(.top, 18)
            }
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
        } message: { Text("Enter the code from your Recovery Kit. Next you will set a new master password and get a new recovery code.") }
    }

    private var lockText: String {
        let s = VaultStore.autoLockSeconds
        return s == 0 ? "right away" : s < 60 ? "after \(s) sec" : s == 60 ? "after 1 min" : s % 3600 == 0 ? "after \(s / 3600) hr" : "after \(s / 60) min"
    }

    private func unlockWithPassword() {
        guard !master.isEmpty, !opening else { return }
        let pw = master
        master = ""
        error = nil
        opening = true
        Task {
            do { try await store.unlockAsync(master: pw) } catch { self.error = error.localizedDescription; failures += 1 }
            opening = false
        }
    }

    private func unlockWithBiometrics() {
        do { try store.unlockWithBiometrics(); error = nil }
        catch VaultError.cancelled { }
        catch { self.error = error.localizedDescription }
    }
}

struct SetupView: View {
    @EnvironmentObject var store: VaultStore
    @State private var stage: Stage = .welcome
    @State private var master = ""
    @State private var confirm = ""
    @State private var useBio = true
    @State private var code: String?
    @State private var error: String?
    @State private var joining = false
    /// The step the vault is on while it is really being made. nil when not working.
    @State private var step: VaultStore.CreateStep?
    @State private var steps: [VaultStore.CreateStep] = []
    @FocusState private var focus: Bool
    /// Short screens (the closed iPhone Duo) get a smaller dial so everything fits without scrolling.
    @State private var short = false
    /// The welcome dial turns once to fully lit as the screen appears.
    @State private var dialSweep = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Stage { case welcome, password }

    private var working: Bool { step != nil }
    private var ready: Bool { PasswordGenerator.masterOK(master) && master == confirm && !working }

    var body: some View {
        if let code {
            RecoveryKitView(code: code) { store.finishSetup() }
        } else if working {
            sealing
        } else {
            Group {
                switch stage {
                case .welcome: welcome
                case .password: password
                }
            }
            .background(GeometryReader { g in
                Color.clear.onAppear { short = g.size.height < 760 }.onChange(of: g.size.height) { _, h in short = h < 760 }
            }.ignoresSafeArea(.keyboard))
            #if DEBUG
            .onAppear(perform: debugStage)
            #endif
        }
    }

    #if DEBUG
    /// Screenshot switch only. Shows a later setup screen with made-up values; never creates anything.
    private func debugStage() {
        switch DemoSeed.stage {
        case "password": stage = .password; master = "tidal mango orbit lantern"; confirm = master
        case "sealing": steps = VaultStore.CreateStep.allCases; step = .enclave
        case "kit": code = "K7M2Q-9XRTA-4HWPE-3NDCV-8BJYF-6LZGU"
        default: break
        }
    }
    #endif

    // MARK: Welcome: the first screen anyone sees

    private var welcome: some View {
        GateLayout {
            SpecBar(left: "VAULT", right: "NO ACCOUNT · NO TRACKING")
            HeroDial(short: short) {
                DialMark(progress: dialSweep, lit: Ink.amber, weight: 0.04)
                    .background(RadialGradient(colors: [Ink.amber.opacity(0.16), .clear], center: .center, startRadius: 0, endRadius: short ? 110 : 160).padding(-60))
                    .onAppear { if reduceMotion { dialSweep = 1 } else { withAnimation(.easeInOut(duration: 1.2).delay(0.2)) { dialSweep = 1 } } }
            }
            Text("Every password. One combination.")
                .font(.largeTitle.weight(.bold)).foregroundStyle(Ink.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, short ? 20 : 32)
            Text("Logins, passkeys, one-time codes and cards, encrypted on your iPhone. Only your master password or \(VaultCrypto.biometryName()) opens them.")
                .font(.body).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            Spacer(minLength: 24)
            SpecPlate(rows: [("KEPT", "On this \(Device.word)"), ("OPENS WITH", "Password, \(VaultCrypto.biometryName())"),
                             ("CIPHER", "AES-256-GCM"), ("SOURCE", "Open source, MIT")])
            Button("Create Your Vault") { withAnimation(.snappy) { stage = .password } }
                .buttonStyle(InkButtonStyle(kind: .primary)).padding(.top, 18)
            Button("Already use Vault? Add this \(Device.word)") { joining = true }
                .font(.subheadline).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle()).padding(.top, 6)
            RestoreOnSetupButton()
        }
        .sheet(isPresented: $joining) { JoinVaultView(sync: nil) { joining = false } }
    }

    // MARK: Master password: the dial is the strength meter

    private var bits: Int { Int(PasswordGenerator.entropy(master)) }

    private var password: some View {
        GateLayout {
            SpecBar(left: "VAULT", right: "STEP 1 OF 3", back: { withAnimation(.snappy) { stage = .welcome } })
            ZStack {
                DialMark(progress: min(Double(bits) / 80, 1), lit: master.count >= 12 ? Ink.amber : Ink.muted, showsCenter: false, weight: 0.04)
                VStack(spacing: 0) {
                    Text(master.isEmpty ? "0" : "\(bits)").font(.mono(focus && short ? 15 : focus || short ? 22 : 28, .medium, relativeTo: .largeTitle)).monospacedDigit()
                        .foregroundStyle(Ink.text).contentTransition(.numericText())
                    if !(focus && short) {
                        Text("BITS").font(.mono(11, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(Ink.muted)
                    }
                }
            }
            .frame(width: focus && short ? 72 : focus ? 104 : short ? 120 : 176, height: focus && short ? 72 : focus ? 104 : short ? 120 : 176)
            .padding(.top, 12)
            .animation(.snappy, value: bits)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Strength \(bits) bits")
            Text("Set a master password").font(.title.weight(.bold)).foregroundStyle(Ink.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 22)
            // On the small screen the advice makes way for the keyboard, so both fields stay in view.
            if !(focus && short) {
                Text("It opens everything. Four or five random words make a strong one that is easy to type. Nobody can reset it, not even Vault.")
                    .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            VStack(spacing: 10) {
                GateField(prompt: "Master password", text: $master, content: .newPassword).focused($focus)
                GateField(prompt: "Type it again", text: $confirm, content: .newPassword).focused($focus)
            }
            .padding(.top, 22)
            strengthLine.padding(.top, 8)
            if master.count >= 12 && bits < 60 && !(focus && short) {
                Text("Longer is stronger. Another random word helps more than symbols.")
                    .font(.footnote).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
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
            Button("Continue", action: create)
                .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!ready)
        }
        .animation(.easeOut(duration: 0.2), value: focus)
        .dismissesKeyboard()
    }

    private var strengthText: String {
        if master.isEmpty { return String(localized: "12 characters minimum").uppercased() }
        let raw = PasswordGenerator.strength(master).rawValue
        let s = Bundle.main.localizedString(forKey: raw, value: raw, table: nil).uppercased()
        if master.count < 12 { return String(localized: "\(s) · \(12 - master.count) more to go").uppercased() }
        if !PasswordGenerator.masterOK(master) { return String(localized: "\(s) · too easy to guess").uppercased() }
        if !confirm.isEmpty && confirm != master { return String(localized: "\(s) · not matching yet").uppercased() }
        if confirm == master { return String(localized: "\(s) · matches").uppercased() }
        return s
    }

    @ViewBuilder private var strengthLine: some View {
        HStack {
            Spacer()
            Text(strengthText)
            Spacer()
        }
        .font(.mono(12, .medium, relativeTo: .caption)).tracking(1)
        .foregroundStyle(master.isEmpty ? Ink.muted : Ink.amber)
        .padding(.horizontal, 4)
    }

    // MARK: Sealing: the real steps, shown as they happen

    private var sealing: some View {
        GateLayout {
            SpecBar(left: "VAULT", right: "STEP 2 OF 3")
            HeroDial(short: short) {
                ZStack {
                    DialMark(progress: Double((steps.firstIndex { $0 == step } ?? 0) + 1) / Double(max(steps.count, 1)), lit: Ink.amber, showsCenter: false, weight: 0.04)
                        .animation(.snappy, value: step)
                    VStack(spacing: 0) {
                        Text("\(Int((Double((steps.firstIndex { $0 == step } ?? 0) + 1) / Double(max(steps.count, 1)) * 100).rounded()))%")
                            .font(.mono(short ? 22 : 28, .medium, relativeTo: .largeTitle)).monospacedDigit()
                            .foregroundStyle(Ink.text).contentTransition(.numericText())
                        Text("SEALED").font(.mono(11, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(Ink.muted)
                    }
                }
            }
            Text("Sealing your vault").font(.title.weight(.bold)).foregroundStyle(Ink.text).padding(.top, short ? 20 : 28)
            Text("This happens on this \(Device.word). Nothing leaves it.").font(.subheadline).foregroundStyle(Ink.mid).padding(.top, 6)
                .padding(.bottom, 28)
            VStack(spacing: 0) {
                ForEach(steps, id: \.self) { s in
                    WorkStep(title: title(s), detail: detail(s),
                             state: s == step ? .now : (step.map { s.rawValue < $0.rawValue } ?? false) ? .done : .next)
                }
            }
            .overlay(alignment: .bottom) { Hairline() }
            Spacer(minLength: 24)
            Text("Takes a few seconds. Keep Vault open.").font(.footnote).foregroundStyle(Ink.muted)
        }
    }

    private func title(_ s: VaultStore.CreateStep) -> String {
        switch s {
        case .stretch: return String(localized: "Stretching your master password")
        case .enclave: return String(localized: "Locking the key to this \(Device.word)")
        case .save: return String(localized: "Saving the sealed vault")
        }
    }

    private func detail(_ s: VaultStore.CreateStep) -> String {
        switch s {
        case .stretch: return "PBKDF2-SHA256 · \(VaultCrypto.defaultIterations.formatted()) ROUNDS"
        case .enclave: return String(localized: "SECURE ENCLAVE · \(VaultCrypto.biometryName().uppercased())")
        case .save: return String(localized: "AES-256-GCM · THIS DEVICE ONLY")
        }
    }

    private func create() {
        let pw = master, bio = useBio && VaultCrypto.biometryAvailable
        master = ""; confirm = ""; error = nil; focus = false
        steps = VaultStore.CreateStep.allCases.filter { $0 != .enclave || bio }
        step = steps.first
        Task {
            do { code = try await store.create(master: pw, useBiometrics: bio) { s in withAnimation(.snappy) { step = s } } }
            catch { self.error = error.localizedDescription }
            step = nil
        }
    }
}

/// One line of real work: done, happening now, or next.
struct WorkStep: View {
    enum State { case done, now, next }
    let title: String
    let detail: String
    let state: State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Group {
                    switch state {
                    case .done: Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(Ink.amber)
                    case .now where reduceMotion: DialMark(ticks: 8, lit: Ink.amber, index: nil, showsCenter: false, weight: 0.12)
                            .frame(width: 14, height: 14)
                    case .now: DialMark(ticks: 8, lit: Ink.amber, index: nil, showsCenter: false, weight: 0.12)
                            .frame(width: 14, height: 14)
                            .phaseAnimator([0.0, 360.0]) { c, a in c.rotationEffect(.degrees(a)) } animation: { a in a == 0 ? nil : .linear(duration: 1.2) }
                    case .next: Circle().stroke(Ink.line, lineWidth: 1.5).frame(width: 8, height: 8)
                    }
                }
                .frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(title)).font(.body).foregroundStyle(state == .next ? Ink.muted : Ink.text).fixedSize(horizontal: false, vertical: true)
                    Text(LocalizedStringKey(detail)).font(.mono(11, .regular, relativeTo: .caption2)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .done ? String(localized: "Done") : state == .now ? String(localized: "In progress") : String(localized: "Next"))
    }
}

/// Mono caption row across the top of the gate screens: "VAULT ... LOCKED".
struct SpecBar: View {
    let left: String
    let right: String
    var back: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let back {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(Ink.amber)
                        .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityLabel("Back")
            }
            // Side by side when they fit; at the largest text sizes the right caption moves under the left.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(left))
                    Spacer()
                    Text(LocalizedStringKey(right))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(left))
                    Text(LocalizedStringKey(right)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.mono(12, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(Ink.mid)
        .frame(minHeight: 44)
    }
}

/// One slot for the dial on every gate screen: same size, same distance from the top bar,
/// so the mark reads as one object changing state from welcome to lock.
struct HeroDial<Content: View>: View {
    var short: Bool
    @ViewBuilder var content: Content
    var body: some View {
        content.frame(width: short ? 120 : 176, height: short ? 120 : 176).padding(.top, 12)
    }
}

/// Mono facts under a hairline: "AES-256-GCM  SECURE ENCLAVE  LOCKS AFTER 5 MIN".
struct SpecStrip: View {
    let items: [String]
    var body: some View {
        VStack(spacing: 10) {
            Hairline()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                        if i > 0 { Text("·").foregroundStyle(Ink.muted) }
                        Text(LocalizedStringKey(t)).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 4) { ForEach(items, id: \.self) { Text($0).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) } }
            }
            .font(.mono(11, .medium, relativeTo: .caption2)).tracking(1).foregroundStyle(Ink.mid)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two-by-two spec plate: the facts that make Vault worth trusting, stated plainly.
struct SpecPlate: View {
    let rows: [(String, String)]
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 0), count: typeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: cols, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.0).font(.mono(10, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(Ink.muted)
                    Text(r.1).font(.mono(13, .medium, relativeTo: .footnote)).foregroundStyle(Ink.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .overlay(alignment: .leading) { if i % 2 == 1 && !typeSize.isAccessibilitySize { Rectangle().fill(Ink.line).frame(width: 0.5) } }
                .overlay(alignment: .top) { if i > (typeSize.isAccessibilitySize ? 0 : 1) { Rectangle().fill(Ink.line).frame(height: 0.5) } }
                .accessibilityElement(children: .combine)
            }
        }
        .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Ink.line, lineWidth: 0.5))
    }
}

/// Required after unlocking with the recovery code: a new master password, then a new recovery code.
/// The vault stays closed until both are done.
struct RecoveryResetView: View {
    @EnvironmentObject var store: VaultStore
    @State private var master = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var error: String?
    @State private var newCode: String?

    private var valid: Bool { PasswordGenerator.masterOK(master) && master == confirm }

    var body: some View {
        if let newCode {
            RecoveryKitView(code: newCode, step: "STEP 2 OF 2", title: "Save your new recovery code",
                            detail: "Your old recovery code no longer opens this vault. Keep this one on paper. Vault shows it once.") {
                store.finishRecovery()
            }
        } else {
            GateLayout {
                SpecBar(left: "VAULT", right: "STEP 1 OF 2")
                Text("Set a new master password").font(.title.weight(.bold)).foregroundStyle(Ink.text)
                    .multilineTextAlignment(.center).padding(.top, 24)
                Text("You opened your vault with the recovery code. Choose a new master password to finish. At least 12 characters; five random words works well.")
                    .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                VStack(spacing: 12) {
                    GateField(prompt: "New master password", text: $master, content: .newPassword).disabled(working)
                    GateField(prompt: "Type it again", text: $confirm, content: .newPassword).disabled(working)
                    if !confirm.isEmpty && master != confirm {
                        Text("The two passwords don't match yet.").font(.footnote).foregroundStyle(Ink.muted)
                    } else if master.count >= 12, let p = PasswordGenerator.masterProblem(master) {
                        Text(p).font(.footnote).foregroundStyle(Ink.amber)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle.fill").font(.subheadline).foregroundStyle(Ink.red)
                    }
                }
                .padding(.top, 24)
                Spacer(minLength: 24)
                Button(working ? String(localized: "Stretching your new password") : String(localized: "Continue"), action: save)
                    .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!valid || working)
                Button("Lock Vault") { store.lock() }
                    .font(.subheadline).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle()).disabled(working)
            }
            .dismissesKeyboard()
        }
    }

    private func save() {
        guard valid, !working else { return }
        working = true; error = nil
        let pw = master
        Task {
            do { newCode = try await store.resetMasterAfterRecovery(new: pw); master = ""; confirm = "" }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

struct RecoveryKitView: View {
    let code: String
    var step = "STEP 3 OF 3"
    var title = "Save your recovery code"
    var detail = String(localized: "The only way back in if you forget your master password. Keep it on paper. Vault shows it once.")
    var done: () -> Void
    @State private var saved = false
    @State private var warned = false
    @State private var sharing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GateLayout {
            SpecBar(left: "VAULT", right: step)
            HeroDial(short: true) {
                ZStack {
                    DialMark(lit: Ink.amber, index: nil, showsCenter: false, weight: 0.04)
                    Image(systemName: "checkmark").font(.system(size: 30, weight: .semibold)).foregroundStyle(Ink.amber)
                }
                .accessibilityLabel("Vault sealed")
            }
            Text(LocalizedStringKey(title)).font(.title.weight(.bold)).foregroundStyle(Ink.text).padding(.top, 16)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(detail))
                .font(.subheadline).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                ForEach(Array(code.split(separator: "-").map(String.init).enumerated()), id: \.offset) { i, g in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.mono(12, .medium, relativeTo: .caption2)).foregroundStyle(Ink.mid)
                        Text(g).font(.mono(22, .medium, relativeTo: .title2)).tracking(4).foregroundStyle(Ink.amber)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18).padding(.horizontal, 8)
            .background(Ink.amberFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Ink.amberLine))
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recovery code")
            .accessibilityValue(Text(code.replacingOccurrences(of: "-", with: ", ")).speechSpellsOutCharacters())
            .padding(.top, 20)
            if warned {
                // A warning step first: anyone who gets this code can open the vault.
                VStack(spacing: 8) {
                    Text("Print it, or save it to Files on this \(Device.word). Do not send it by message or email, and do not put it in notes or a shared folder. Anyone with this code can open your vault.")
                        .font(.footnote).foregroundStyle(Ink.amber).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button { sharing = true } label: { Label("Print or Save to Files", systemImage: "printer") }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle())
                }
                .padding(.top, 4)
            } else {
                Button { warned = true } label: { Label("Print or save a copy", systemImage: "printer") }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle()).padding(.top, 4)
            }
            Spacer(minLength: 12)
            InkToggle(isOn: $saved, label: "I wrote it down")
                .padding(.horizontal, 16).frame(minHeight: 52)
                .background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Button("Open My Vault", action: done)
                .buttonStyle(InkButtonStyle(kind: .primary)).disabled(!saved).padding(.top, 12)
        }
        .dismissesKeyboard()
        .sheet(isPresented: $sharing) {
            RecoveryKitShare(text: "Vault Recovery Kit\n\nRecovery code: \(code)\n\nKeep this on paper, offline.")
                .presentationDetents([.medium, .large])
        }
    }
}

/// The system share sheet for the Recovery Kit, without Messages, Mail, Copy and posting services.
struct RecoveryKitShare: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        vc.excludedActivityTypes = [.message, .mail, .copyToPasteboard, .postToFacebook, .postToTwitter, .postToWeibo,
                                    .postToTencentWeibo, .postToFlickr, .postToVimeo, .assignToContact, .addToReadingList,
                                    .collaborationCopyLink, .collaborationInviteWithLink, .sharePlay, .airDrop]
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
