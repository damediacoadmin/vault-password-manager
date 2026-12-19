import Foundation

/// Steps of the last device-link attempt, kept on this device so a failed scan leaves evidence the
/// owner can read in Settings. Never holds codes, keys or QR contents: only what kind of thing happened.
enum LinkTrace {
    static let key = TestMode.isOn ? "testLinkTrace" + TestMode.slot : "linkTrace"
    static let maxLines = 40

    static func start(_ what: String) {
        UserDefaults.standard.set([line(what)], forKey: key)
        Diag.log.notice("link: \(what, privacy: .public)")
    }

    static func add(_ what: String) {
        var l = lines
        l.append(line(what))
        UserDefaults.standard.set(Array(l.suffix(maxLines)), forKey: key)
        Diag.log.notice("link: \(what, privacy: .public)")
    }

    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    /// Describes a scanned code without its contents.
    static func kind(of s: String) -> String {
        let l = s.lowercased()
        for p in [DeviceLink.prefix, ChromeLink.prefix, "vault-join:", "otpauth://", "otpauth-migration://", "http://", "https://"]
            where l.hasPrefix(p) { return "\(p.trimmingCharacters(in: CharacterSet(charactersIn: ":/"))) code, \(s.utf8.count) characters" }
        return "unknown code, \(s.utf8.count) characters"
    }

    private static func line(_ what: String) -> String {
        "\(Date().formatted(date: .omitted, time: .standard))  \(what)"
    }
}
