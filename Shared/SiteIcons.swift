import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Website icons for login tiles. Off unless you turn on Website Icons in Settings.
///
/// When on, Vault asks each saved site directly for its own icon (apple-touch-icon, then favicon).
/// No third-party icon service is used, so no one else learns which sites you have. Each site can
/// see that its icon was fetched, which is why this is opt-in. Icons are kept in memory only and
/// are never written to disk, so the list of your sites is not left outside the sealed vault.
@MainActor
final class SiteIcons: ObservableObject {
    static let shared = SiteIcons()
    static let settingKey = "siteIcons"
    static let maxBytes = 300_000

    @Published private var images: [String: Image] = [:]
    private var tried: Set<String> = []
    private var running = 0

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 6
        c.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: c)
    }()

    func image(for host: String) -> Image? { images[Self.key(host)] }

    static func key(_ host: String) -> String { host.lowercased() }

    /// Only ordinary public web names: no IP addresses, local names or ports.
    nonisolated static func fetchable(_ host: String) -> Bool {
        let h = host.lowercased()
        guard h.contains("."), !h.hasSuffix(".local"), !h.hasSuffix(".localhost"), !h.hasSuffix(".internal"),
              !h.contains(":"), h.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil,
              h.range(of: #"^[0-9.]+$"#, options: .regularExpression) == nil else { return false }
        return true
    }

    func load(_ host: String) async {
        let k = Self.key(host)
        guard UserDefaults.standard.bool(forKey: Self.settingKey), Self.fetchable(k), !tried.contains(k) else { return }
        tried.insert(k)
        while running >= 4 { try? await Task.sleep(nanoseconds: 100_000_000) }
        running += 1
        defer { running -= 1 }
        for path in ["/apple-touch-icon.png", "/favicon.ico"] {
            guard let url = URL(string: "https://\(k)\(path)"),
                  let data = await fetch(url), let img = Self.decode(data) else { continue }
            images[k] = img
            return
        }
    }

    private func fetch(_ url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let (bytes, resp) = try? await session.bytes(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https" else { return nil }
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count > Self.maxBytes { return nil }
            }
        } catch { return nil }
        return data
    }

    /// Decoded and redrawn small, so nothing but pixels is kept.
    static func decode(_ data: Data) -> Image? {
        #if os(iOS)
        guard let ui = UIImage(data: data), ui.size.width >= 16, ui.size.height >= 16 else { return nil }
        let r = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let small = r.image { _ in ui.draw(in: CGRect(x: 0, y: 0, width: 64, height: 64)) }
        return Image(uiImage: small)
        #else
        guard let ns = NSImage(data: data), ns.size.width >= 16, ns.size.height >= 16 else { return nil }
        let small = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in ns.draw(in: rect); return true }
        return Image(nsImage: small)
        #endif
    }

    /// Turning the setting off forgets every icon at once.
    func forgetAll() { images = [:]; tried = [] }
}
