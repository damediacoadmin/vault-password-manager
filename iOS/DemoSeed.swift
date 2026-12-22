#if DEBUG
import Foundation

/// Debug builds only: `-demo` fills a throwaway vault with made-up items for screenshots.
/// Extra screenshot switches (Debug only, never in Release):
///   -tab N          open tab N (0 Vault, 1 Health, 2 Generate, 3 Settings)
///   -open Title     push the item with this title
///   -edit           also open its editor
///   -locked         lock the demo vault after seeding
///   -recovered      lock, then unlock with the recovery code (shows the required new-password step)
///   -fresh          erase and show first-run setup
///   -stage S        with -fresh: open setup at password, sealing or kit (sealing and kit are frozen mockups of the real screens)
///   -empty          with -demo: an unlocked vault with no items (the first-run home screen)
///   -nocover        never show the privacy cover, so simctl screenshots work
///   -demoCount N    with -demo: add N more made-up items (speed tests)
enum DemoSeed {
    static var args: [String] { ProcessInfo.processInfo.arguments }
    static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static var tab: Int? { value("-tab").flatMap(Int.init) }
    static var openTitle: String? { value("-open") }
    static var edit: Bool { args.contains("-edit") }
    static var stage: String? { value("-stage") }
    static var noCover: Bool { args.contains("-nocover") }

    @MainActor static func runIfRequested(_ store: VaultStore) {
        if args.contains("-fresh") { store.eraseEverything(); return }
        guard args.contains("-demo") else { return }
        store.eraseEverything()
        let code = try? store.create(master: "demo-only-not-real-0", useBiometrics: false)
        store.finishSetup()
        if args.contains("-empty") { return }
        let old = Date().addingTimeInterval(-3 * 365 * 86_400)
        var items: [VaultItem] = [
            VaultItem(title: "GitHub", username: "damedia-admin", password: "harbor-Tangle-7-velvet-Orbit", urls: ["github.com"], otp: "JBSWY3DPEHPK3PXP", collection: "Work", passwordChanged: Date().addingTimeInterval(-130 * 86_400), lastUsed: Date()),
            VaultItem(title: "Cloudflare", username: "dave@example.com", password: "quartz-Ember-3-saddle-river", urls: ["cloudflare.com", "dash.cloudflare.com", "app:com.cloudflare.app"], otp: "KRSXG5CTMVRXEZLU", collection: "Work", lastUsed: Date().addingTimeInterval(-600)),
            VaultItem(title: "Stripe", username: "billing@example.com", password: "Summer2019!", urls: ["stripe.com"], collection: "Work", lastUsed: Date().addingTimeInterval(-3600)),
            VaultItem(title: "Old forum", username: "dave", password: "Summer2019!", urls: ["forum.example.org"], passwordChanged: old),
            VaultItem(title: "Utility bill", username: "dmiller", password: "password1", urls: ["utility.example.com"], passwordChanged: old),
            VaultItem(title: "Google Workspace", username: "dave@example.com", password: "maple-Pilot-9-dune-Falcon", urls: ["google.com"])
        ]
        items.append(VaultItem(title: "Google Personal", username: "dave@example.com", password: "Summer2019!", urls: ["https://accounts.google.com"], favorite: true))
        items.append(VaultItem(title: "Google Work", username: "other@example.com", password: "orbit-Lamp-4-tide-Quill", urls: ["https://myaccount.google.com"], favorite: true))
        items.append(VaultItem(title: "0.1", username: "admin", password: "admin", urls: ["10.0.0.1"]))
        items.append(VaultItem(kind: .card, title: "Visa Business", fields: [.init(label: "Number", value: "4111111111114021", secret: true), .init(label: "Expires", value: "04/29")], lastUsed: Date().addingTimeInterval(-7200)))
        items.append(VaultItem(kind: .note, title: "Wi-Fi at the office", notes: "Network: Studio\nPassword: in the drawer"))
        if let n = value("-demoCount").flatMap(Int.init), n > 0 { items += PerfProbe.items(n) }
        store.add(items)
        if args.contains("-locked") { store.lock() }
        if args.contains("-recovered"), let code { store.lock(); try? store.unlock(recoveryCode: code) }
    }
}
#endif
