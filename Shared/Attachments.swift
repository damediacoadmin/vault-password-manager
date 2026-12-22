import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// A photo or file kept with an item.
///
/// Zero knowledge: the file is cut into chunks of up to 1 MB and each chunk is sealed (AES-256-GCM)
/// on the device with a random key made for this file. That key lives only here, inside the sealed
/// vault. The server stores the sealed chunks under random ids and cannot open them; it does not see
/// the file name, type or size either (the chunks are padded to whole sizes only by the cipher, so a
/// chunk count and rough size are all it learns).
///
/// Chunks are not inside the vault blob, so a 10 MB photo does not make every sync 10 MB.
struct Attachment: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var name: String
    /// Uniform type identifier, e.g. "public.jpeg".
    var type: String
    /// Plain size in bytes.
    var size: Int
    /// The per-file key (32 bytes). Never leaves the sealed vault.
    var key: Data
    /// Server ids of the sealed chunks, in order (32 hex characters each).
    var chunks: [String]
    /// SHA-256 of the whole plain file, checked after opening.
    var digest: Data
    var added: Date = Date()
    /// Removed by the person. Hidden, and deleted for good (with its chunks) after the Trash period,
    /// like an item, so another device that still shows it can sync first.
    var removed: Date? = nil
}

enum AttachmentError: LocalizedError, Equatable {
    case tooLarge, itemFull, vaultFull, damaged, missing
    var errorDescription: String? {
        switch self {
        case .tooLarge: return String(localized: "That file is larger than \(AttachmentLimits.fileMB) MB. Vault keeps files up to \(AttachmentLimits.fileMB) MB.")
        case .itemFull: return String(localized: "An item can hold up to \(AttachmentLimits.perItem) files.")
        case .vaultFull: return String(localized: "Your vault is out of room for files (\(AttachmentLimits.vaultMB) MB in all). Remove some first.")
        case .damaged: return String(localized: "This file could not be opened. It may be damaged.")
        case .missing: return String(localized: "This file has not arrived on this device yet. Connect to the internet, then try again.")
        }
    }
}

enum AttachmentLimits {
    static let chunk = 1_000_000                     // plain bytes per sealed chunk
    static let fileMB = 10
    static let file = fileMB * 1024 * 1024           // per file
    static let perItem = 20                          // files per item
    static let vaultMB = 180
    static let vault = vaultMB * 1024 * 1024         // all files of all items (the server allows 250 MiB of sealed text)
}

extension VaultItem {
    /// Files shown on the item (not removed).
    var files: [Attachment] { (attachments ?? []).filter { $0.removed == nil } }
}

extension VaultPayload {
    /// Plain bytes of every file still kept, removed ones included until they expire.
    var attachmentBytes: Int { items.reduce(0) { $0 + ($1.attachments ?? []).reduce(0) { $0 + $1.size } } }
    /// Every chunk id any item still refers to.
    var referencedChunks: Set<String> { Set(items.flatMap { ($0.attachments ?? []).flatMap(\.chunks) }) }
}

enum AttachmentCrypto {
    private static func aad(_ a: UUID, _ i: Int, _ n: Int) -> Data { Data("vault-att-v1/\(a.uuidString)/\(i)/\(n)".utf8) }

    /// Seals a file. Returns the attachment (with its key) and the sealed chunks by id.
    static func seal(_ data: Data, name: String, type: String) throws -> (Attachment, [String: Data]) {
        guard data.count <= AttachmentLimits.file else { throw AttachmentError.tooLarge }
        let key = SymmetricKey(size: .bits256)
        let id = UUID()
        let n = max(1, Int((Double(data.count) / Double(AttachmentLimits.chunk)).rounded(.up)))
        var ids: [String] = [], sealed: [String: Data] = [:]
        for i in 0..<n {
            let part = data.subdata(in: (i * AttachmentLimits.chunk)..<min(data.count, (i + 1) * AttachmentLimits.chunk))
            let box = try AES.GCM.seal(part, using: key, authenticating: aad(id, i, n))
            guard let combined = box.combined else { throw AttachmentError.damaged }
            let chunkID = randomID()
            ids.append(chunkID); sealed[chunkID] = combined
        }
        let att = Attachment(id: id, name: cleanName(name), type: type, size: data.count,
                             key: key.withUnsafeBytes { Data($0) }, chunks: ids, digest: Data(SHA256.hash(data: data)))
        return (att, sealed)
    }

    /// Opens a file from its sealed chunks, in order. Any change, swap or reorder of a chunk fails.
    static func open(_ a: Attachment, chunks: [Data]) throws -> Data {
        guard a.key.count == 32, chunks.count == a.chunks.count else { throw AttachmentError.damaged }
        let key = SymmetricKey(data: a.key)
        var out = Data(capacity: a.size)
        for (i, c) in chunks.enumerated() {
            guard let box = try? AES.GCM.SealedBox(combined: c),
                  let part = try? AES.GCM.open(box, using: key, authenticating: aad(a.id, i, chunks.count)) else { throw AttachmentError.damaged }
            out.append(part)
        }
        guard out.count == a.size, Data(SHA256.hash(data: out)) == a.digest else { throw AttachmentError.damaged }
        return out
    }

    static func randomID() -> String {
        var b = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }

    /// A file name safe to show and to write to a temporary folder.
    static func cleanName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        let t = s.unicodeScalars.filter { !bad.contains($0) }.map(String.init).joined().trimmingCharacters(in: .whitespaces)
        let n = t.hasPrefix(".") ? "file" + t : t
        return n.isEmpty ? "File" : String(n.prefix(120))
    }
}

/// Sealed chunks kept on this device, plus which still need uploading or deleting on the server.
/// Everything here is already sealed with a per-file key that only the vault holds.
enum ChunkCache {
    static var dir: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let name = TestMode.isOn ? (TestMode.slot.isEmpty ? "VaultTestChunks" : "VaultTestChunks-" + TestMode.slot) : "VaultChunks"
        let d = base.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            #if os(iOS)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true,
                                                     attributes: [.protectionKey: FileProtectionType.complete])
            #else
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            #endif
        }
        return d
    }

    private static func valid(_ id: String) -> Bool { id.count == 32 && id.allSatisfy { $0.isHexDigit && !$0.isUppercase } }
    private static func url(_ id: String) -> URL? { valid(id) ? dir.appendingPathComponent(id) : nil }

    static func read(_ id: String) -> Data? { url(id).flatMap { try? Data(contentsOf: $0) } }
    static func has(_ id: String) -> Bool { url(id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    static func write(_ id: String, _ data: Data) throws {
        guard let u = url(id) else { throw AttachmentError.damaged }
        #if os(iOS)
        try data.write(to: u, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: u, options: .atomic)
        #endif
    }
    static func remove(_ id: String) { if let u = url(id) { try? FileManager.default.removeItem(at: u) } }

    private static let pendingKey = TestMode.isOn ? "testChunksToUpload" + TestMode.slot : "chunksToUpload"
    private static let doomedKey = TestMode.isOn ? "testChunksToDelete" + TestMode.slot : "chunksToDelete"
    /// Uploaded chunks stay on this list until a vault upload that refers to them has succeeded, so a
    /// crash in between re-uploads them (the server answers "exists" for ones it has).
    static var pending: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: pendingKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: pendingKey) }
    }
    static var doomed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: doomedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: doomedKey) }
    }

    /// Saves a freshly sealed file's chunks and queues them for upload.
    static func stage(_ sealed: [String: Data]) throws {
        for (id, d) in sealed { try write(id, d) }
        pending.formUnion(sealed.keys)
    }

    /// Drops chunks nothing refers to any more: from this device now, from the server at the next sync.
    static func forget(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids { remove(id) }
        pending.subtract(ids)
        doomed.formUnion(ids)
    }

    /// Erase: every chunk and both lists.
    static func eraseAll() {
        try? FileManager.default.removeItem(at: dir)
        for k in [Sync.reconcileKey, Sync.hadFilesKey] { UserDefaults.standard.removeObject(forKey: k) }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        UserDefaults.standard.removeObject(forKey: doomedKey)
    }
}

// MARK: Adding, removing and opening files

extension VaultStore {
    /// Seals a file and adds it to an item. The sealed chunks stay on this device until the next sync
    /// uploads them.
    @discardableResult
    func addFile(_ data: Data, name: String, type: String, to itemID: UUID) throws -> Attachment {
        guard var it = items.first(where: { $0.id == itemID }) else { throw VaultError.noVault }
        guard data.count <= AttachmentLimits.file else { throw AttachmentError.tooLarge }
        guard it.files.count < AttachmentLimits.perItem else { throw AttachmentError.itemFull }
        guard payload.attachmentBytes + data.count <= AttachmentLimits.vault else { throw AttachmentError.vaultFull }
        let (att, sealed) = try AttachmentCrypto.seal(data, name: name, type: type)
        try ChunkCache.stage(sealed)
        it.attachments = (it.attachments ?? []) + [att]
        upsert(it)
        return att
    }

    /// Removes a file from an item. It is deleted for good after the Trash period.
    func removeFile(_ fileID: UUID, from itemID: UUID) {
        guard var it = items.first(where: { $0.id == itemID }),
              let i = it.attachments?.firstIndex(where: { $0.id == fileID }) else { return }
        it.attachments?[i].removed = Date()
        upsert(it)
    }

    /// Renames a file.
    func renameFile(_ fileID: UUID, in itemID: UUID, to name: String) {
        guard var it = items.first(where: { $0.id == itemID }),
              let i = it.attachments?.firstIndex(where: { $0.id == fileID }) else { return }
        it.attachments?[i].name = AttachmentCrypto.cleanName(name)
        upsert(it)
    }

    /// Every sealed chunk this vault refers to, for a backup. Throws `.missing` when some have not
    /// been downloaded to this device (call `Sync.downloadAllFiles` first).
    func sealedFilesForBackup() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for id in payload.referencedChunks {
            guard let d = ChunkCache.read(id) else { throw AttachmentError.missing }
            out[id] = d
        }
        return out
    }

    /// Keeps the sealed chunks from a restored backup that the vault refers to, and queues them for upload.
    func adoptBackupFiles(_ files: [String: Data]?) {
        guard let files, !files.isEmpty else { return }
        let wanted = payload.referencedChunks
        var staged: [String: Data] = [:]
        for (id, d) in files where wanted.contains(id) && !ChunkCache.has(id) { staged[id] = d }
        try? ChunkCache.stage(staged)
    }
}

/// A file opened for viewing: written to a private temporary folder, removed again when closed.
enum OpenedFile {
    static var dir: URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("VaultOpen", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return d
    }

    static func write(_ data: Data, name: String) throws -> URL {
        let folder = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let u = folder.appendingPathComponent(AttachmentCrypto.cleanName(name))
        #if os(iOS)
        try data.write(to: u, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: u, options: .atomic)
        #endif
        return u
    }

    /// Removes every opened copy. Called when a preview closes, when the vault locks and at launch.
    static func clearAll() { try? FileManager.default.removeItem(at: dir) }
}

// MARK: Server side of files

extension Sync {
    enum FileSyncError: Error { case full }

    private static func blobURL(_ id: String, _ chunk: String) -> URL {
        base.appendingPathComponent(id).appendingPathComponent("blob").appendingPathComponent(chunk)
    }

    private static func request(_ url: URL, _ method: String, _ token: String, body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "content-type") }
        return r
    }

    /// Uploads one sealed chunk. "Already there" counts as done (chunks never change).
    static func putChunk(id: String, token: String, chunk: String, data: Data) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["data": data.base64EncodedString()])
        let (_, resp) = try await URLSession.shared.data(for: request(blobURL(id, chunk), "PUT", token, body: body))
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 409: return
        case 413: throw FileSyncError.full
        case 410: throw SyncError.retired
        default: throw URLError(.badServerResponse)
        }
    }

    static func getChunk(id: String, token: String, chunk: String) async throws -> Data? {
        let (d, resp) = try await URLSession.shared.data(for: request(blobURL(id, chunk), "GET", token))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard code == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = o["data"] as? String, let data = Data(base64Encoded: s) else { throw URLError(.badServerResponse) }
        return data
    }

    static func deleteChunk(id: String, token: String, chunk: String) async throws {
        let (_, resp) = try await URLSession.shared.data(for: request(blobURL(id, chunk), "DELETE", token))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    }

    struct ServerChunk { var id: String; var created: Date }
    static func listChunks(id: String, token: String) async throws -> [ServerChunk] {
        let (d, resp) = try await URLSession.shared.data(for: request(base.appendingPathComponent(id).appendingPathComponent("blobs"), "GET", token))
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let list = o["blobs"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
        return list.compactMap { e in
            guard let i = e["id"] as? String else { return nil }
            return ServerChunk(id: i, created: Date(timeIntervalSince1970: ((e["created"] as? Double) ?? 0) / 1000))
        }
    }

    /// Before a vault upload: sends the chunks of files added on this device. Chunks of files removed
    /// before they were ever uploaded are dropped instead.
    func uploadPendingFiles(id: String, token: String) async throws {
        let wanted = store.payload.referencedChunks
        var pending = ChunkCache.pending
        let dropped = pending.subtracting(wanted)
        if !dropped.isEmpty { for c in dropped { ChunkCache.remove(c) }; pending.subtract(dropped); ChunkCache.pending = pending }
        for c in pending.sorted() {
            guard let d = ChunkCache.read(c) else { ChunkCache.pending.remove(c); continue }
            status = String(localized: "Uploading files")
            try await Self.putChunk(id: id, token: token, chunk: c, data: d)
        }
    }

    /// After a vault upload that includes them, the uploaded chunks no longer need sending.
    func markFilesUploaded() {
        ChunkCache.pending = ChunkCache.pending.subtracting(store.payload.referencedChunks)
    }

    nonisolated static let reconcileKey = TestMode.isOn ? "testFilesReconciled" + TestMode.slot : "filesReconciled"
    nonisolated static let hadFilesKey = TestMode.isOn ? "testHadFiles" + TestMode.slot : "hadFiles"
    /// How long a chunk on the server may go without any item referring to it before it is deleted.
    /// Long enough for another device to finish adding a file (chunks first, then the vault).
    static var orphanGrace: TimeInterval = 24 * 3600

    /// Once a day, after a successful sync: deletes chunks on the server that no item refers to any
    /// more (files removed over 30 days ago, items deleted for good), drops them from this device, and
    /// uploads again any chunk this device holds that the server lost.
    func reconcileFiles(id: String, token: String, force: Bool = false) async {
        let last = UserDefaults.standard.double(forKey: Self.reconcileKey)
        let wanted = store.payload.referencedChunks
        // A vault that has never had files costs no extra request.
        guard !wanted.isEmpty || UserDefaults.standard.bool(forKey: Self.hadFilesKey) else { return }
        guard force || Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        guard let server = try? await Self.listChunks(id: id, token: token) else { return }
        UserDefaults.standard.set(!wanted.isEmpty || !server.isEmpty, forKey: Self.hadFilesKey)
        let have = Set(server.map(\.id))
        let cutoff = Date().addingTimeInterval(-Self.orphanGrace)
        for c in server where !wanted.contains(c.id) && c.created < cutoff {
            try? await Self.deleteChunk(id: id, token: token, chunk: c.id)
        }
        for c in wanted.subtracting(have) {
            if let d = ChunkCache.read(c) { try? await Self.putChunk(id: id, token: token, chunk: c, data: d) }
        }
        Self.dropUnreferencedLocalChunks(wanted)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.reconcileKey)
    }

    /// Removes sealed chunks on this device that no item refers to and that are not waiting to upload.
    nonisolated static func dropUnreferencedLocalChunks(_ wanted: Set<String>) {
        let pending = ChunkCache.pending
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ChunkCache.dir.path)) ?? []
        for n in names where !wanted.contains(n) && !pending.contains(n) { ChunkCache.remove(n) }
    }

    /// The plain bytes of a file: from this device, or downloaded (still sealed) and kept here.
    static func fileData(_ a: Attachment, store: VaultStore) async throws -> Data {
        var sealed: [Data] = []
        for c in a.chunks {
            if let d = ChunkCache.read(c) { sealed.append(d); continue }
            guard configured, UserDefaults.standard.bool(forKey: enabledKey), let k = store.syncKey,
                  let d = try? await getChunk(id: vaultID(k), token: token(k), chunk: c) else { throw AttachmentError.missing }
            try? ChunkCache.write(c, d)
            sealed.append(d)
        }
        let att = a
        return try await Task.detached(priority: .userInitiated) { try AttachmentCrypto.open(att, chunks: sealed) }.value
    }

    /// Downloads every file this vault refers to that is not on this device yet (for a backup).
    static func downloadAllFiles(store: VaultStore) async throws {
        let missing = store.payload.referencedChunks.filter { !ChunkCache.has($0) }
        guard !missing.isEmpty else { return }
        guard configured, UserDefaults.standard.bool(forKey: enabledKey), let k = store.syncKey else { throw AttachmentError.missing }
        let id = vaultID(k), tok = token(k)
        for c in missing.sorted() {
            guard let d = try await getChunk(id: id, token: tok, chunk: c) else { throw AttachmentError.missing }
            try ChunkCache.write(c, d)
        }
    }

    /// Moves every file to a new sync identity (a key change). The old identity is retired afterwards,
    /// which deletes its chunks on the server.
    static func copyFiles(store: VaultStore, from old: (id: String, token: String)?, to new: (id: String, token: String)) async throws {
        for c in store.payload.referencedChunks.sorted() {
            var d = ChunkCache.read(c)
            if d == nil, let old { d = try await getChunk(id: old.id, token: old.token, chunk: c); if let d { try? ChunkCache.write(c, d) } }
            guard let d else { continue }   // lost everywhere already; the file shows as damaged
            try await putChunk(id: new.id, token: new.token, chunk: c, data: d)
        }
    }
}

/// SF Symbol for a file type.
enum FilesSymbol {
    static func of(_ type: String) -> String {
        guard let t = UTType(type) else { return "doc" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .pdf) { return "doc.richtext" }
        if t.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
