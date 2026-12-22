import SwiftUI
import UniformTypeIdentifiers

/// Settings panel: encrypted backup, restore, and the unencrypted export behind re-authentication.
struct MacBackupPanel: View {
    @EnvironmentObject var store: VaultStore
    @State private var backup: ExportFile?
    @State private var savingBackup = false
    @State private var choosingRestore = false
    @State private var restoreBox: MacRestoreBox?
    @State private var exportingPlain = false
    @State private var message: String?

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                Text("A backup is one encrypted file that opens only with your master password or recovery code. Restoring merges it into your vault; nothing is replaced or doubled.")
                    .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Back up vault") {
                        Task {
                            // Files live apart from the vault: fetch any this device has not downloaded yet.
                            do { try await Sync.downloadAllFiles(store: store); backup = ExportFile(data: try store.makeBackup()); savingBackup = true; message = nil }
                            catch { message = error.localizedDescription }
                        }
                    }
                    .buttonStyle(InkButtonStyle(kind: .accentOutline, height: 36)).frame(width: 160)
                    Button("Restore from backup") { choosingRestore = true }
                        .buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 190)
                    Button("Export unencrypted") { exportingPlain = true }
                        .buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 180)
                }
                if let message { Text(message).font(.plex(12)).foregroundStyle(Ink.amber) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .fileExporter(isPresented: $savingBackup, document: backup, contentType: VaultBackup.contentType,
                      defaultFilename: VaultBackup.filename("Vault backup", ext: VaultBackup.fileExtension)) { res in
            if case .failure(let e) = res { message = e.localizedDescription } else { message = String(localized: "Backup saved.") }
            backup = nil
        }
        .background(EmptyView().fileImporter(isPresented: $choosingRestore, allowedContentTypes: [VaultBackup.contentType, .json, .data]) { res in
            message = nil
            if let data = MacRestoreBox.read(res, message: &message) { restoreBox = MacRestoreBox(data: data) }
        })
        .sheet(item: $restoreBox) { box in MacRestoreBackup(data: box.data) { restoreBox = nil } }
        .sheet(isPresented: $exportingPlain) { MacPlainExport() }
    }
}

struct MacRestoreBox: Identifiable {
    let id = UUID()
    let data: Data

    static func read(_ result: Result<URL, Error>, message: inout String?) -> Data? {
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

struct MacRestoreBackup: View {
    @EnvironmentObject var store: VaultStore
    let data: Data
    var done: () -> Void
    @State private var secret = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Restore backup")
            Text(store.state == .unlocked
                 ? "Use the master password or recovery code that was in use when this backup was made. Its items are merged into your vault: newer edits win and nothing is doubled."
                 : "Use the master password or recovery code that was in use when this backup was made. It becomes the vault on this Mac.")
                .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            MacField(label: "Master password or recovery code", text: $secret, secure: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100)
                    .keyboardShortcut(.cancelAction).disabled(working)
                Button(working ? "Opening" : "Restore") {
                    working = true; error = nil
                    let s = secret
                    Task {
                        do { try await store.restoreBackup(data, secret: s, useBiometrics: store.state == .empty); secret = ""; done() }
                        catch { self.error = error.localizedDescription }
                        working = false
                    }
                }
                .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 110).keyboardShortcut(.defaultAction)
                .disabled(secret.isEmpty || working)
            }
        }
        .padding(24).frame(width: 460).background(Ink.bg)
    }
}

struct MacPlainExport: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State private var csv = true
    @State private var understood = false
    @State private var master = ""
    @State private var file: ExportFile?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Export unencrypted")
            Text("Anyone who gets this file can read every password in it.").font(.plex(16, .semibold)).foregroundStyle(Ink.amber)
            Text("The file is not encrypted. Save it only somewhere you control, use it, then delete it. For a copy to keep, use Back up vault instead.")
                .font(.plex(13)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $csv) { Text("Logins as CSV").tag(true); Text("Everything as JSON").tag(false) }
                .pickerStyle(.segmented).labelsHidden()
            InkToggle(isOn: $understood, label: "I understand")
            MacField(label: "Master password", text: $master, secure: true)
            if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use \(VaultCrypto.biometryName())") { Task { await export(viaMaster: false) } }
                    .buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 150).disabled(!understood)
                Button("Export") { Task { await export(viaMaster: true) } }
                    .buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(width: 100).disabled(!understood || master.isEmpty)
            }
        }
        .padding(24).frame(width: 480).background(Ink.bg)
        .fileExporter(isPresented: $saving, document: file, contentType: csv ? .commaSeparatedText : .json,
                      defaultFilename: VaultBackup.filename("Vault export UNENCRYPTED", ext: csv ? "csv" : "json")) { res in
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
            guard await ExportAuth.confirm(reason: "export your vault without encryption") else { error = String(localized: "Not confirmed. Nothing was exported."); return }
        }
        do {
            file = ExportFile(data: csv ? PlainExport.csv(store.payload) : try PlainExport.json(store.payload))
            saving = true
        } catch { self.error = error.localizedDescription }
    }
}

/// First-run screen: bring back a vault from a backup file.
struct MacRestoreOnSetup: View {
    @State private var choosing = false
    @State private var box: MacRestoreBox?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("Restore from a backup") { choosing = true }.buttonStyle(.plain).font(.plex(14)).foregroundStyle(Ink.amber)
            if let error { Text(error).font(.plex(12)).foregroundStyle(Ink.red) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [VaultBackup.contentType, .json, .data]) { res in
            error = nil
            if let data = MacRestoreBox.read(res, message: &error) { box = MacRestoreBox(data: data) }
        }
        .sheet(item: $box) { b in MacRestoreBackup(data: b.data) { box = nil } }
    }
}
