import SwiftUI
import UniformTypeIdentifiers

/// Settings: encrypted backup, restore, and the unencrypted export behind re-authentication.
struct BackupSection: View {
    @EnvironmentObject var store: VaultStore
    @State private var backup: ExportFile?
    @State private var savingBackup = false
    @State private var choosingRestore = false
    @State private var restoreData: RestoreBox?
    @State private var exportingPlain = false
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                Task {
                    // Files live apart from the vault: fetch any this device has not downloaded yet.
                    do { try await Sync.downloadAllFiles(store: store); backup = ExportFile(data: try store.makeBackup()); savingBackup = true; message = nil }
                    catch { message = error.localizedDescription }
                }
            } label: { rowLabel("Back Up Vault", "lock.doc") }
            .listRowBackground(Ink.row)
            .fileExporter(isPresented: $savingBackup, document: backup, contentType: VaultBackup.contentType,
                          defaultFilename: VaultBackup.filename("Vault backup", ext: VaultBackup.fileExtension)) { res in
                if case .failure(let e) = res { message = e.localizedDescription } else { message = String(localized: "Backup saved. It opens only with your master password or recovery code.") }
                backup = nil
            }
            Button { choosingRestore = true } label: { rowLabel("Restore from Backup", "arrow.counterclockwise") }
                .listRowBackground(Ink.row)
                .fileImporter(isPresented: $choosingRestore, allowedContentTypes: [VaultBackup.contentType, .json, .data]) { res in
                    message = nil
                    if let data = RestoreBox.read(res, error: &message) { restoreData = RestoreBox(data: data) }
                }
            Button { exportingPlain = true } label: { rowLabel("Export Unencrypted", "exclamationmark.triangle") }
                .listRowBackground(Ink.row)
        } header: {
            Text("Backup and Export")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message { Text(message).foregroundStyle(Ink.amber) }
                Text("A backup is one encrypted file. Keep it somewhere other than this \(Device.word). Restoring merges it into your vault; nothing is replaced or doubled.")
            }
        }
        .sheet(item: $restoreData) { box in NavigationStack { RestoreBackupView(data: box.data) { restoreData = nil } } }
        .sheet(isPresented: $exportingPlain) { NavigationStack { PlainExportView() } }
    }

    private func rowLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Ink.amber).frame(width: 24)
            Text(LocalizedStringKey(title)).foregroundStyle(Ink.text)
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

/// A picked backup file, read into memory while access to it is granted.
struct RestoreBox: Identifiable {
    let id = UUID()
    let data: Data

    static func read(_ result: Result<URL, Error>, error message: inout String?) -> Data? {
        switch result {
        case .success(let url):
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                _ = try VaultBackup.decode(data)
                return data
            } catch let e { message = e.localizedDescription }
        case .failure(let e): message = e.localizedDescription
        }
        return nil
    }
}

/// Asks for the backup's master password or recovery code, then restores (or merges) it.
struct RestoreBackupView: View {
    @EnvironmentObject var store: VaultStore
    let data: Data
    var done: () -> Void
    @State private var secret = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                SecureField("Master password or recovery code", text: $secret)
                    .textContentType(.password).listRowBackground(Ink.row)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let error { Text(error).foregroundStyle(Ink.red) }
                    Text(store.state == .unlocked
                         ? "Use the master password or recovery code that was in use when this backup was made. Its items are merged into your vault: newer edits win and nothing is doubled."
                         : "Use the master password or recovery code that was in use when this backup was made. It becomes the vault on this \(Device.word).")
                }
            }
            Section {
                Button(working ? String(localized: "Opening the backup") : String(localized: "Restore"), action: restore)
                    .buttonStyle(InkButtonStyle(kind: .primary)).disabled(secret.isEmpty || working)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
        }
        .inkList()
        .dismissesKeyboard()
        .navigationTitle("Restore Backup").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done).disabled(working) } }
    }

    private func restore() {
        working = true; error = nil
        let s = secret
        Task {
            do { try await store.restoreBackup(data, secret: s, useBiometrics: store.state == .empty); secret = ""; done() }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

/// Unencrypted export: a clear warning, Face ID or the master password, then the system save sheet.
struct PlainExportView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    enum Kind: String, CaseIterable, Identifiable { case csv = "Logins as CSV", json = "Everything as JSON"; var id: String { rawValue } }
    @State private var kind = Kind.csv
    @State private var understood = false
    @State private var master = ""
    @State private var file: ExportFile?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Anyone who gets this file can read every password in it.", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(Ink.amber)
                    Text("The file is not encrypted. Save it only somewhere you control, use it, then delete it. For a copy to keep, use Back Up Vault instead.")
                        .font(.subheadline).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4).listRowBackground(Ink.row)
                Toggle("I understand", isOn: $understood).listRowBackground(Ink.row)
            }
            Section {
                Picker("Format", selection: $kind) { ForEach(Kind.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) } }
                    .listRowBackground(Ink.row)
            } footer: {
                Text(kind == .csv ? String(localized: "Logins only, with the columns most password managers and browsers import.") : String(localized: "Every item, including cards, notes, one-time code secrets and passkeys."))
            }
            Section {
                SecureField("Master password", text: $master).textContentType(.password).listRowBackground(Ink.row)
                Button("Export with Master Password") { Task { await export(viaMaster: true) } }
                    .disabled(!understood || master.isEmpty).listRowBackground(Ink.row)
                Button("Export with \(VaultCrypto.biometryName())") { Task { await export(viaMaster: false) } }
                    .disabled(!understood).listRowBackground(Ink.row)
            } header: {
                Text("Confirm it's you")
            } footer: {
                if let error { Text(error).foregroundStyle(Ink.red) }
            }
        }
        .inkList()
        .dismissesKeyboard()
        .navigationTitle("Export Unencrypted").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .fileExporter(isPresented: $saving, document: file, contentType: kind == .csv ? .commaSeparatedText : .json,
                      defaultFilename: VaultBackup.filename("Vault export UNENCRYPTED", ext: kind == .csv ? "csv" : "json")) { res in
            file = nil
            if case .failure(let e) = res { error = e.localizedDescription } else { dismiss() }
        }
    }

    private func export(viaMaster: Bool) async {
        error = nil
        if viaMaster {
            let pw = master; master = ""
            do { try await store.verifyMasterAsync(pw) } catch { self.error = error.localizedDescription; return }
        } else {
            guard await ExportAuth.confirm(reason: "Export your vault without encryption") else { error = String(localized: "Not confirmed. Nothing was exported."); return }
        }
        do {
            file = ExportFile(data: kind == .csv ? PlainExport.csv(store.payload) : try PlainExport.json(store.payload))
            saving = true
        } catch { self.error = error.localizedDescription }
    }
}

/// First-run screen: bring back a vault from a backup file instead of creating a new one.
struct RestoreOnSetupButton: View {
    @State private var choosing = false
    @State private var box: RestoreBox?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 4) {
            Button("Restore from a Backup") { choosing = true }
                .font(.subheadline).foregroundStyle(Ink.amber).buttonStyle(TextLinkStyle())
            if let error { Text(error).font(.footnote).foregroundStyle(Ink.red) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [VaultBackup.contentType, .json, .data]) { res in
            error = nil
            if let data = RestoreBox.read(res, error: &error) { box = RestoreBox(data: data) }
        }
        .sheet(item: $box) { b in NavigationStack { RestoreBackupView(data: b.data) { box = nil } } }
    }
}
