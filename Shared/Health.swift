import Foundation
import CryptoKit

struct HealthReport {
    var weak: [VaultItem] = []
    var reused: [[VaultItem]] = []
    var old: [VaultItem] = []
    var breached: [VaultItem] = []
    var total = 0

    var reusedCount: Int { reused.reduce(0) { $0 + $1.count } }
    var toFix: Int { Set(weak.map(\.id) + reused.flatMap { $0.map(\.id) } + breached.map(\.id)).count }

    /// 0 to 100. Breaches count triple, reuse double.
    var score: Int {
        guard total > 0 else { return 100 }
        let penalty = Double(breached.count * 3 + reusedCount * 2 + weak.count) / Double(total * 3)
        return max(0, min(100, Int((1 - penalty) * 100 - Double(old.count) / Double(total) * 5)))
    }

    var label: String {
        switch score {
        case 90...: return String(localized: "Excellent")
        case 75..<90: return String(localized: "Good")
        case 50..<75: return String(localized: "Needs work")
        default: return String(localized: "At risk")
        }
    }

    static func build(_ items: [VaultItem], breachedIDs: Set<UUID> = []) -> HealthReport {
        let logins = items.filter { $0.kind == .login && !$0.password.isEmpty }
        var r = HealthReport(total: logins.count)
        r.weak = logins.filter { PasswordGenerator.strength($0.password) == .weak }
        r.reused = Dictionary(grouping: logins, by: \.password).values.filter { $0.count > 1 }.sorted { $0.count > $1.count }
        let twoYears = Date().addingTimeInterval(-2 * 365 * 86_400)
        r.old = logins.filter { $0.passwordChanged < twoYears }
        r.breached = logins.filter { breachedIDs.contains($0.id) }
        return r
    }
}

/// Checks passwords against Have I Been Pwned's free Pwned Passwords list using k-anonymity:
/// only the first 5 characters of each password's SHA-1 fingerprint ever leave the device,
/// and responses are padded so the server cannot tell which one matched.
enum BreachCheck {
    /// A check that could not finish. Never reported as "no breaches".
    struct Failure: LocalizedError {
        var errorDescription: String? { "Could not check for breaches. Try again when you are online." }
    }

    /// Lets tests stand in for the network. Returns the response body for a range prefix, or throws.
    nonisolated(unsafe) static var fetchRange: (String) async throws -> String = { prefix in
        guard let url = URL(string: "https://api.pwnedpasswords.com/range/\(prefix)") else { throw Failure() }
        var req = URLRequest(url: url)
        req.setValue("true", forHTTPHeaderField: "Add-Padding")
        req.setValue("Vault-password-manager", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let body = String(data: data, encoding: .utf8) else { throw Failure() }
        return body
    }

    /// `progress` gets (lookups done, lookups total) after each range lookup finishes. Throws `Failure`
    /// if any lookup fails, so a partial or offline check is never shown as a clean result.
    static func breachedIDs(_ items: [VaultItem], progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> Set<UUID> {
        var byPrefix = [String: [(suffix: String, id: UUID)]]()
        for it in items where it.kind == .login && !it.password.isEmpty {
            let hex = Insecure.SHA1.hash(data: Data(it.password.utf8)).map { String(format: "%02X", $0) }.joined()
            byPrefix[String(hex.prefix(5)), default: []].append((String(hex.dropFirst(5)), it.id))
        }
        var hits = Set<UUID>()
        let total = byPrefix.count
        var done = 0
        await progress(0, total)
        var failed = false
        let fetch = fetchRange
        await withTaskGroup(of: Set<UUID>?.self) { group in
            for (prefix, entries) in byPrefix {
                group.addTask {
                    guard let body = try? await fetch(prefix) else { return nil }
                    var found = Set<UUID>()
                    for line in body.split(whereSeparator: \.isNewline) {
                        let parts = line.split(separator: ":")
                        guard parts.count == 2, let n = Int(parts[1].trimmingCharacters(in: .whitespaces)), n > 0 else { continue }
                        for e in entries where e.suffix == parts[0] { found.insert(e.id) }
                    }
                    return found
                }
            }
            for await s in group {
                guard let s else { failed = true; continue }
                hits.formUnion(s); done += 1; await progress(done, total)
            }
        }
        if failed { throw Failure() }
        return hits
    }
}

/// Whether the user chose to check passwords against the breach list. Nothing is sent until they turn it on.
enum BreachSettings {
    static let key = TestMode.isOn ? "testBreachChecks" : "breachChecks"
    /// nil until the user decides.
    static var choice: Bool? {
        get { UserDefaults.standard.object(forKey: key) as? Bool }
        set { if let newValue { UserDefaults.standard.set(newValue, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
    }
}
