import SwiftUI

/// Standalone password generator window (Window menu, Option-Command-G, or Generator in the sidebar).
/// Works while Vault is locked: it only makes passwords and never reads the vault.
struct MacGeneratorWindow: View {
    @State private var options = PasswordGenerator.saved
    @State private var value = PasswordGenerator.make(PasswordGenerator.saved)
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Password generator")
            Text(colored(value)).font(.mono(20, .medium)).textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .padding(14)
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.control))
                .accessibilityLabel("Generated password \(value)")
            let s = PasswordGenerator.strength(value), bits = Int(PasswordGenerator.entropy(value))
            Eyebrow("\(s.rawValue) · \(bits) bits")
            GeneratorControls(options: $options)
                .onChange(of: options) { _, o in PasswordGenerator.saved = o; value = PasswordGenerator.make(o); copied = false }
            HStack {
                Button("New password") { value = PasswordGenerator.make(options); copied = false }
                    .buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).keyboardShortcut("r", modifiers: .command)
                Button(copied ? "Copied" : "Copy") { Clipboard.copy(value); copied = true }
                    .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).keyboardShortcut(.defaultAction)
            }
            Text("Copied passwords stay on this Mac and clear from the clipboard after 60 seconds.")
                .font(.plex(12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24).frame(width: 440).background(Ink.bg)
        .vaultAppearance().tint(Ink.amber)
    }

    /// Letters in white, digits and symbols in amber, so look-alike characters are easier to tell apart.
    private func colored(_ s: String) -> AttributedString {
        var a = AttributedString()
        for ch in s {
            var c = AttributedString(String(ch))
            c.foregroundColor = ch.isLetter ? Ink.text : Ink.amber
            a += c
        }
        return a
    }
}

/// Settings > Erase Vault from This Mac: Touch ID or the master password first, then a confirmation.
struct MacErasePanel: View {
    @EnvironmentObject var store: VaultStore
    @EnvironmentObject var sync: Sync
    @State private var proving = false
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                Text("Removes every item, the sync setting and Vault's other data from this Mac. Your other devices and the synced copy stay unless you choose to delete it too.")
                    .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                Button("Erase Vault from This Mac") {
                    Task { if await store.confirmOwner(reason: "erase Vault from this Mac") { confirming = true } else { proving = true } }
                }
                .buttonStyle(InkButtonStyle(kind: .destructive, height: 36)).frame(width: 240)
                if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $proving) { MacEraseProof { proving = false; confirming = true } }
        .confirmationDialog("Erase every item from this Mac?", isPresented: $confirming) {
            if sync.enabled && Sync.configured {
                Button("Erase and Delete Synced Copy", role: .destructive) {
                    Task {
                        do { try await sync.deleteServerCopy(); store.eraseEverything(); error = nil }
                        catch { self.error = "Nothing was erased. " + error.localizedDescription }
                    }
                }
                Button("Erase from This Mac Only", role: .destructive) { store.eraseEverything() }
            } else {
                Button("Erase Vault", role: .destructive) { store.eraseEverything() }
            }
        } message: { Text("This cannot be undone. Make a backup first if you are not sure.") }
    }
}

struct MacEraseProof: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    let proved: () -> Void
    @State private var master = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Confirm it's you")
            Text("Enter your master password to erase Vault from this Mac.").font(.plex(14)).foregroundStyle(Ink.text)
            MacField(label: "Master password", text: $master, secure: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100).keyboardShortcut(.cancelAction)
                Button("Continue") {
                    let pw = master; master = ""
                    Task {
                        do { try await store.verifyMasterAsync(pw); dismiss(); try? await Task.sleep(nanoseconds: 300_000_000); proved() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(InkButtonStyle(kind: .destructive, height: 36)).frame(width: 110).keyboardShortcut(.defaultAction).disabled(master.isEmpty)
            }
        }
        .padding(24).frame(width: 420).background(Ink.bg)
    }
}

/// Window menu: Password Generator, Option-Command-G.
struct GeneratorMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Password Generator") { openWindow(id: "generator") }.keyboardShortcut("g", modifiers: [.command, .option])
    }
}
