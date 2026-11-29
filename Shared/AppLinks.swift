import Foundation

/// Public web pages set at build time (VAULT_PRIVACY_URL, VAULT_SUPPORT_URL in local.yml).
/// Settings shows a link only when one is set, so nothing points at a page that does not exist.
enum AppLinks {
    static var privacy: URL? { url("VaultPrivacyURL") }
    static var support: URL? { url("VaultSupportURL") }

    private static func url(_ key: String) -> URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !s.isEmpty, !s.hasPrefix("$("), let u = URL(string: s), u.scheme == "https" else { return nil }
        return u
    }
}
