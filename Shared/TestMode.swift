import Foundation

/// Debug-only sandbox so the Mac app can be tested end to end without touching the real vault:
/// a separate Keychain namespace, socket folder and no sync or system AutoFill updates.
/// Turned on with the VAULT_TEST_MODE=1 environment variable. Release builds ignore it.
enum TestMode {
    static let isOn: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["VAULT_TEST_MODE"] == "1"
        #else
        return false
        #endif
    }()

    /// Optional second test namespace (VAULT_TEST_SLOT=b), so two test copies of the app can run side by
    /// side as two separate devices. Letters and digits only, at most 8. Empty outside test mode.
    static let slot: String = {
        guard isOn, let s = ProcessInfo.processInfo.environment["VAULT_TEST_SLOT"], !s.isEmpty, s.count <= 8,
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "" }
        return s
    }()

    #if os(macOS)
    /// Folder that holds Vault's private sockets.
    static var supportDir: URL {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Vault", isDirectory: true)
        let dir = isOn ? base.appendingPathComponent(slot.isEmpty ? "Test" : "Test-" + slot, isDirectory: true) : base
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }
    #endif
}

/// Auto-lock limits. The Mac had a "Never" choice (0); it now means the longest allowed, 8 hours.
enum AutoLockLimit {
    static let macLongest = 8 * 3600
    static func mac(_ stored: Int?) -> Int {
        guard let s = stored else { return 900 }
        return s <= 0 || s > macLongest ? macLongest : s
    }
}
