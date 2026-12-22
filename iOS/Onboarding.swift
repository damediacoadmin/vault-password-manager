import SwiftUI
import AuthenticationServices
import UniformTypeIdentifiers

/// Whether Vault is turned on as a password provider in iOS Settings, read from the system's
/// credential identity store. Refreshed when Vault comes to the front.
@MainActor
final class AutoFillStatus: ObservableObject {
    static let shared = AutoFillStatus()
    @Published private(set) var enabled: Bool?

    func refresh() {
        ASCredentialIdentityStore.shared.getState { state in
            Task { @MainActor in AutoFillStatus.shared.enabled = state.isEnabled }
        }
    }

    /// Opens Vault's page in AutoFill & Passwords settings (iOS 17 and later).
    func openSettings() {
        Task {
            do { try await ASSettingsHelper.openCredentialProviderAppSettings() }
            catch { if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) } }
        }
    }
}

/// "Import passwords": pick an export file, review it, then move the items in. Used from the empty
/// home screen and from Settings.
struct ImportFlow: ViewModifier {
    @Binding var isPresented: Bool
    /// Scan a Google Authenticator "Transfer accounts" QR code instead of choosing a file.
    @Binding var scanning: Bool
    @State private var result: DashlaneImport.Result?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.zip, .commaSeparatedText, .json, .plainText]) { res in
                switch res {
                case .success(let url):
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    do { result = try DashlaneImport.read(data: Data(contentsOf: url), filename: url.lastPathComponent); error = nil }
                    catch { self.error = error.localizedDescription }
                case .failure(let e): error = e.localizedDescription
                }
            }
            .sheet(item: $result) { r in NavigationStack { ImportReview(result: r) { result = nil } } }
            .fullScreenCover(isPresented: $scanning) {
                QRScannerView(title: "Scan Authenticator export",
                              hint: "In Google Authenticator, choose Transfer accounts, then Export accounts, and point the camera at the QR code.",
                              accept: { $0.lowercased().hasPrefix("otpauth-migration://") }) { text in
                    scanning = false
                    guard let text else { return }
                    do { result = try DashlaneImport.read(data: Data(text.utf8), filename: "Google Authenticator") }
                    catch { self.error = error.localizedDescription }
                }
            }
            .alert("Could not import", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
    }
}

extension View {
    func importFlow(isPresented: Binding<Bool>, scanning: Binding<Bool> = .constant(false)) -> some View {
        modifier(ImportFlow(isPresented: isPresented, scanning: scanning))
    }
}

/// One row that shows whether AutoFill is on, with a button to the right settings page.
struct AutoFillStep: View {
    @ObservedObject var status = AutoFillStatus.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: status.enabled == true ? "checkmark.circle.fill" : "key.viewfinder")
                .font(.title3).foregroundStyle(status.enabled == true ? Ink.green : Ink.amber).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.enabled == true ? String(localized: "AutoFill is on") : String(localized: "Turn on AutoFill")).font(.body.weight(.medium)).foregroundStyle(Ink.text)
                Text(status.enabled == true ? String(localized: "Vault fills logins in Safari and apps.") : String(localized: "Let Vault fill logins in Safari and apps."))
                    .font(.subheadline).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if status.enabled != true {
                Button("Turn On") { status.openSettings() }.buttonStyle(.bordered).tint(Ink.amber)
            }
        }
        .accessibilityElement(children: .combine)
        .onAppear { status.refresh() }
        .onChange(of: phase) { _, p in if p == .active { status.refresh() } }
    }
}

/// The empty home screen: get passwords in, or add the first login, and turn on AutoFill.
struct FirstRunView: View {
    var importPasswords: () -> Void
    var addLogin: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DialMark(progress: 0).frame(width: 56, height: 56).accessibilityHidden(true)
                Text("Your vault is empty").font(.title2.weight(.bold)).foregroundStyle(Ink.text)
                Text("Bring your passwords over from another app, or add your first login.")
                    .font(.body).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                Button(action: importPasswords) { Label("Import Passwords", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                    .buttonStyle(InkButtonStyle(kind: .primary))
                Button(action: addLogin) { Label("Add a Login", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(InkButtonStyle(kind: .accentOutline))
                Text("Import reads exports from Dashlane, 1Password, Bitwarden, LastPass, Chrome and Apple Passwords, on this \(Device.word) only.")
                    .font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                AutoFillStep()
                    .padding(16).background(Ink.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.top, 8)
            }
            .padding(20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .contentMargins(.bottom, 88, for: .scrollContent)
        .background(Ink.bg)
    }
}
