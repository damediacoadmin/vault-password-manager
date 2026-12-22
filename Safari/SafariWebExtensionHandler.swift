import AppKit
import SafariServices

// Vault for Safari: the native side of the web extension.
// Safari hands this extension only messages from Vault's own extension code. It holds no secrets:
// each message is relayed to the Vault Mac app over a private socket in Vault's app group folder,
// where the app checks this extension's signature and enforces pairing and every rule, exactly as
// for Chrome and Firefox.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        var req = message.compactMapValues { v -> String? in
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            return nil
        }
        let rid = message["rid"] ?? 0
        req["rid"] = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var reply = SafariRelay.ask(req)
            reply["rid"] = rid
            let out = NSExtensionItem()
            out.userInfo = [SFExtensionMessageKey: reply]
            context.completeRequest(returningItems: [out], completionHandler: nil)
        }
    }
}

enum SafariRelay {
    /// Vault's app group, shared with the Mac app (Team ID prefixed, so no registration is needed).
    static var socketPath: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "VaultAppGroup") as? String,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return dir.appendingPathComponent("safari.sock").path
    }

    /// Opens Vault in the background when it is not running, then waits up to 6 seconds for it.
    static func ask(_ req: [String: String]) -> [String: Any] {
        let first = askOnce(req)
        guard first["code"] as? String == "offline", req["cmd"] != "ai-wait" else { return first }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.damediaco.vault.mac") {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
            NSWorkspace.shared.openApplication(at: app, configuration: cfg)
        }
        for _ in 0..<12 {
            usleep(500_000)
            let r = askOnce(req)
            if r["code"] as? String != "offline" { return r }
        }
        return first
    }

    static func askOnce(_ req: [String: String]) -> [String: Any] {
        guard let path = socketPath else { return ["ok": false, "code": "offline", "error": "Open Vault on your Mac."] }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return ["ok": false, "code": "offline", "error": "Could not reach Vault."] }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return ["ok": false, "code": "offline", "error": "Could not reach Vault."] }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { return ["ok": false, "code": "offline", "error": "Open Vault on your Mac."] }
        guard var d = try? JSONSerialization.data(withJSONObject: req) else { return ["ok": false, "error": "Bad request."] }
        d.append(0x0A)
        _ = d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) }
        d.resetBytes(in: 0..<d.count)
        var buf = [UInt8](repeating: 0, count: 8192)
        var out = Data()
        while !out.contains(0x0A) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        guard let line = out.split(separator: 0x0A).first,
              let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            return ["ok": false, "code": "offline", "error": "No answer from Vault."]
        }
        return obj
    }
}
