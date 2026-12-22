import SwiftUI
import AppKit
import QuickLook
import UniformTypeIdentifiers

/// Item detail on the Mac: photos and files kept with the item, sealed with the vault.
struct MacFilesPanel: View {
    @EnvironmentObject var store: VaultStore
    let item: VaultItem
    @State private var preview: URL?
    @State private var busy = false
    @State private var message: String?
    @State private var removing: Attachment?

    var body: some View {
        Panel {
            VStack(spacing: 0) {
                HStack {
                    Eyebrow("Files")
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    CapsButton("Add file") { choose() }.help("Add a photo or file, sealed with your vault (up to \(AttachmentLimits.fileMB) MB)")
                }
                .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
                ForEach(item.files) { f in
                    Hairline()
                    HStack {
                        Image(systemName: FilesSymbol.of(f.type)).foregroundStyle(Ink.amber).frame(width: 20).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.name).font(.plex(14)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)).font(.plex(12)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        CapsButton("Open", color: Ink.mid) { open(f) }.help("Show \(f.name) in Quick Look")
                        CapsButton("Save", color: Ink.mid) { save(f) }.help("Save an unencrypted copy of \(f.name)")
                        CapsButton("Remove", color: Ink.red) { removing = f }
                    }
                    .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
                    .accessibilityElement(children: .contain)
                }
                if let message {
                    Hairline()
                    Text(message).font(.plex(12)).foregroundStyle(Ink.amber).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in if new == nil, let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers { _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in add(url) } } } }
            return true
        }
        .confirmationDialog("Remove \(removing?.name ?? "this file")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove File", role: .destructive) { if let f = removing { store.removeFile(f.id, from: item.id) }; removing = nil }
        } message: { Text("It is deleted from all your devices after 30 days.") }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose photos or files to keep with \(item.displayName).")
        guard panel.runModal() == .OK else { return }
        for u in panel.urls { add(u) }
    }

    private func add(_ url: URL) {
        message = nil
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= AttachmentLimits.file else { throw AttachmentError.tooLarge }
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? .data
            try store.addFile(try Data(contentsOf: url), name: url.lastPathComponent, type: type.identifier, to: item.id)
        } catch { message = error.localizedDescription }
    }

    private func open(_ f: Attachment) {
        busy = true; message = nil
        Task {
            defer { busy = false }
            do { preview = try OpenedFile.write(try await Sync.fileData(f, store: store), name: f.name) }
            catch { message = error.localizedDescription }
        }
    }

    private func save(_ f: Attachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = f.name
        panel.message = String(localized: "This copy is not encrypted.")
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        busy = true; message = nil
        Task {
            defer { busy = false }
            do { try await Sync.fileData(f, store: store).write(to: dest, options: .atomic) }
            catch { message = error.localizedDescription }
        }
    }
}
