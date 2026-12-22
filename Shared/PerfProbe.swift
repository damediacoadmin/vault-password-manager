#if DEBUG
import Foundation
import CryptoKit

/// Debug builds only: speed and memory with a large throwaway vault (test mode only). Used by
/// `PerformanceTests` on iPhone and by the Mac with VAULT_TEST_PERF=<count>.
enum PerfProbe {
    static let master = "perf-test-only-not-real-0"

    /// Made-up items: mostly logins, some cards and notes, a few shared passwords, realistic lengths.
    static func items(_ n: Int) -> [VaultItem] {
        let words = ["harbor", "tangle", "velvet", "orbit", "quartz", "ember", "saddle", "river", "maple", "pilot", "dune", "falcon"]
        return (0..<n).map { i in
            let w = words[i % words.count], v = words[(i / 12) % words.count]
            switch i % 10 {
            case 8:
                return VaultItem(kind: .card, title: "Card \(i)", fields: [.init(label: "Number", value: "411111111111\(String(format: "%04d", i % 10_000))", secret: true),
                                                                          .init(label: "Expires", value: "04/29")])
            case 9:
                return VaultItem(kind: .note, title: "Note \(i)", notes: String(repeating: "\(w) \(v) ", count: 20))
            default:
                var it = VaultItem(kind: .login, title: "\(w.capitalized) \(v) \(i)", username: "user\(i)@example.com",
                                   password: i % 50 == 0 ? "Summer2019!" : "\(w)-\(v.capitalized)-\(i)-\(words[(i + 3) % 12])",
                                   urls: ["https://\(w)\(i).example.com/login"])
                it.collection = i % 7 == 0 ? "Work" : ""
                it.lastUsed = i % 3 == 0 ? Date().addingTimeInterval(-Double(i) * 60) : nil
                return it
            }
        }
    }

    private static func time(_ f: () throws -> Void) rethrows -> Double {
        let t = DispatchTime.now().uptimeNanoseconds; try f(); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }
    private static func time(_ f: () async throws -> Void) async rethrows -> Double {
        let t = DispatchTime.now().uptimeNanoseconds; try await f(); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }

    static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    /// Times, in milliseconds, plus sizes. Erases the test-mode vault first and leaves it erased.
    @MainActor static func run(count: Int) async throws -> [(String, Double)] {
        guard TestMode.isOn else { return [] }
        let store = VaultStore()
        store.eraseEverything()
        var out: [(String, Double)] = []
        let memStart = residentMB()
        out.append(("create vault (password stretching)", try time { _ = try store.create(master: master, useBiometrics: false) }))
        store.finishSetup()
        let made = items(count)
        out.append(("add \(count) items and save", time { store.add(made) }))
        out.append(("save one edit", time { var it = store.items[count / 2]; it.notes = "edited"; store.upsert(it) }))
        let sealed = try VaultCrypto.sealPayload(store.payload, key: store.syncKey!)
        out.append(("sealed vault size, KB", Double(sealed.count) / 1024))
        store.lock()
        out.append(("unlock with master password", try await time { try await store.unlockAsync(master: master) }))
        out.append(("build home list (sort, collections, health)", time { _ = HomeIndex(store.items, breached: []) }))
        let index = HomeIndex(store.items, breached: [])
        out.append(("search as you type (\"orb\")", time { _ = index.items(sort: .name, collection: nil, query: "orb") }))
        var other = store.payload
        for i in stride(from: 0, to: other.items.count, by: 10) { other.items[i].notes = "changed"; other.items[i].modified = Date() }
        out.append(("merge two copies (sync)", time { _ = Sync.merge(store.payload, other) }))
        out.append(("memory used by the test, MB", residentMB() - memStart))
        store.eraseEverything()
        return out
    }
}
#endif
