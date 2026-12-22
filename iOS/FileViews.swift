import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers

/// Item detail: photos and files kept with the item, sealed with the vault.
struct FilesSection: View {
    @EnvironmentObject var store: VaultStore
    let item: VaultItem
    @State private var pickingPhoto: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var preview: URL?
    @State private var busy: UUID?
    @State private var adding = false
    @State private var message: String?
    @State private var removing: Attachment?

    var body: some View {
        Section {
            ForEach(item.files) { f in
                Button { open(f) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: Self.symbol(f.type)).foregroundStyle(Ink.amber).frame(width: 22).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).foregroundStyle(Ink.text).lineLimit(2)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)).font(.subheadline).foregroundStyle(Ink.mid)
                        }
                        Spacer(minLength: 4)
                        if busy == f.id { ProgressView().accessibilityLabel("Opening") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Ink.row)
                .accessibilityHint("Opens the file")
                .swipeActions { Button("Remove", role: .destructive) { removing = f } }
                .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { removing = f } }
                .accessibilityAction(named: "Remove file") { removing = f }
            }
            Menu {
                Button("Choose Photo", systemImage: "photo") { showPhotos = true }
                Button("Choose File", systemImage: "doc") { showFiles = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperclip").accessibilityHidden(true)
                    Text("Add Photo or File").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if adding { ProgressView() }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .foregroundStyle(Ink.amber)
            .disabled(adding)
            .listRowBackground(Ink.row)
        } header: {
            Text("Files")
        } footer: {
            Text(message ?? "Sealed with your vault. Up to \(AttachmentLimits.fileMB) MB each.")
                .foregroundStyle(message == nil ? Ink.muted : Ink.amber)
        }
        .photosPicker(isPresented: $showPhotos, selection: $pickingPhoto, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: pickingPhoto) { _, p in if let p { addPhoto(p) } }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item]) { addFile($0) }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in if new == nil, let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) } }
        .confirmationDialog("Remove \(removing?.name ?? "this file")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove File", role: .destructive) { if let f = removing { store.removeFile(f.id, from: item.id) }; removing = nil }
        } message: {
            Text("It is deleted from all your devices after 30 days.")
        }
    }

    private func open(_ f: Attachment) {
        busy = f.id; message = nil
        Task {
            defer { busy = nil }
            do { preview = try OpenedFile.write(try await Sync.fileData(f, store: store), name: f.name) }
            catch { message = error.localizedDescription }
        }
    }

    private func addPhoto(_ p: PhotosPickerItem) {
        adding = true; message = nil
        Task {
            defer { adding = false; pickingPhoto = nil }
            do {
                guard let data = try await p.loadTransferable(type: Data.self) else { return }
                let type = p.supportedContentTypes.first ?? .jpeg
                let name = "Photo \(Date().formatted(date: .abbreviated, time: .shortened)).\(type.preferredFilenameExtension ?? "jpg")"
                try store.addFile(data, name: name, type: type.identifier, to: item.id)
            } catch { message = error.localizedDescription }
        }
    }

    private func addFile(_ r: Result<URL, Error>) {
        message = nil
        guard case .success(let url) = r else { if case .failure(let e) = r { message = e.localizedDescription }; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= AttachmentLimits.file else { throw AttachmentError.tooLarge }
            let data = try Data(contentsOf: url)
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? .data
            try store.addFile(data, name: url.lastPathComponent, type: type.identifier, to: item.id)
        } catch { message = error.localizedDescription }
    }
    static func symbol(_ type: String) -> String { FilesSymbol.of(type) }
}
