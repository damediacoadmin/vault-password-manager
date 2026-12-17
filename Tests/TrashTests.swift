import XCTest
@testable import Vault

/// Delete moves to the Trash; restore, delete now, empty, and expiry after 30 days.
@MainActor
final class TrashTests: XCTestCase {
    private var store: VaultStore!

    override func setUp() async throws {
        Lockout.reset()
        VaultStore().eraseEverything()
        store = VaultStore()
        _ = try store.create(master: "trash-test-master-pw", useBiometrics: false)
        store.finishSetup()
    }
    override func tearDown() async throws { VaultStore().eraseEverything() }

    private func login(_ t: String) -> VaultItem { VaultItem(kind: .login, title: t, username: "u", password: "p-\(t)", urls: ["\(t.lowercased()).example"]) }

    func testDeleteMovesToTrashAndHidesEverywhere() throws {
        let a = login("Alpha"); store.upsert(a); store.upsert(login("Beta"))
        store.delete(a.id)
        XCTAssertEqual(store.items.map(\.title), ["Beta"])
        XCTAssertEqual(store.trashedItems.map(\.title), ["Alpha"])
        XCTAssertEqual(store.lastTrashed?.id, a.id, "Undo is offered")
        XCTAssertTrue(store.logins(for: "alpha.example").isEmpty, "not offered for AutoFill, Chrome or Claude")
        XCTAssertNil(store.payload.deleted?[a.id.uuidString], "no deletion marker yet")

        // Still trashed after locking and opening again.
        store.lock()
        try store.unlock(master: "trash-test-master-pw")
        XCTAssertEqual(store.trashedItems.map(\.title), ["Alpha"])
        XCTAssertNil(store.lastTrashed)
    }

    func testRestoreDeleteNowAndEmpty() {
        let a = login("A"), b = login("B"), c = login("C")
        for x in [a, b, c] { store.upsert(x); store.delete(x.id) }
        store.restore(a.id)
        XCTAssertEqual(store.items.map(\.title), ["A"])
        store.deleteNow(b.id)
        XCTAssertEqual(store.trashedItems.map(\.title), ["C"])
        XCTAssertNotNil(store.payload.deleted?[b.id.uuidString], "delete now leaves a marker so it syncs")
        store.emptyTrash()
        XCTAssertTrue(store.trashedItems.isEmpty)
        XCTAssertNotNil(store.payload.deleted?[c.id.uuidString])
        XCTAssertEqual(store.items.count, 1)
    }

    func testTrashExpiresAfterThirtyDaysOnUnlock() throws {
        var old = login("Old"); old.trashed = Date().addingTimeInterval(-31 * 86_400)
        var recent = login("Recent"); recent.trashed = Date().addingTimeInterval(-29 * 86_400)
        store.add([old, recent])
        store.lock()
        try store.unlock(master: "trash-test-master-pw")
        XCTAssertEqual(store.trashedItems.map(\.title), ["Recent"])
        XCTAssertNotNil(store.payload.deleted?[old.id.uuidString])
    }
}

final class TrashMergeTests: XCTestCase {
    private func item(_ modified: Date, trashed: Date? = nil) -> VaultItem {
        var it = VaultItem(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, kind: .login, title: "T", modified: modified)
        it.trashed = trashed
        return it
    }

    func testNewerTrashOrRestoreWins() {
        let t1 = Date().addingTimeInterval(-200), t2 = Date().addingTimeInterval(-100)
        var a = VaultPayload(), b = VaultPayload()
        a.items = [item(t1)]; b.items = [item(t2, trashed: t2)]
        XCTAssertNotNil(Sync.merge(a, b).items.first?.trashed, "trash move syncs")
        XCTAssertNotNil(Sync.merge(b, a).items.first?.trashed)
        a.items = [item(t2.addingTimeInterval(50))]
        XCTAssertNil(Sync.merge(a, b).items.first?.trashed, "a later restore syncs")
    }

    func testExpiredTrashBecomesMarkerInMerge() {
        var a = VaultPayload()
        let old = Date().addingTimeInterval(-40 * 86_400)
        a.items = [item(old, trashed: old)]
        let m = Sync.merge(a, VaultPayload())
        XCTAssertTrue(m.items.isEmpty)
        XCTAssertNotNil(m.deleted?["00000000-0000-0000-0000-000000000001"])
        // The other device's stale copy does not bring it back.
        var stale = VaultPayload(); stale.items = [item(old)]
        XCTAssertTrue(Sync.merge(m, stale).items.isEmpty)
    }

    func testOldVaultWithoutTrashFieldStillOpens() throws {
        let json = #"{"version":1,"items":[{"id":"00000000-0000-0000-0000-000000000002","kind":"login","title":"Old","username":"u","password":"p","urls":[],"otp":"","notes":"","fields":[],"collection":"","favorite":false,"aiAllowed":true,"created":0,"modified":0,"passwordChanged":0,"history":[]}],"aiLog":[],"aiEnabled":false,"autoLockSeconds":60}"#
        let p = try JSONDecoder.vault.decode(VaultPayload.self, from: Data(json.utf8))
        XCTAssertNil(p.items.first?.trashed)
    }
}

final class EditDraftTests: XCTestCase {
    func testEmptyItemsCannotBeSaved() {
        XCTAssertFalse(VaultItem(kind: .login).hasContent)
        XCTAssertFalse(VaultItem(kind: .card, title: "  ", fields: [.init(label: "Number", value: "")]).hasContent)
        XCTAssertTrue(VaultItem(kind: .note, notes: "hi").hasContent)
        XCTAssertTrue(VaultItem(kind: .card, fields: [.init(label: "Number", value: "4111")]).hasContent)
    }

    func testUnchangedEditHasNoChanges() {
        let it = VaultItem(kind: .login, title: "X", username: "u", password: "p", urls: ["x.example", "app:ABC.com.x"])
        XCTAssertEqual(VaultItem.editDraft(it, password: "p", websites: ["x.example"], apps: ["app:ABC.com.x"]), VaultItem.editDraft(it))
        XCTAssertNotEqual(VaultItem.editDraft(it, password: "p2", websites: ["x.example"], apps: ["app:ABC.com.x"]), VaultItem.editDraft(it))
        var card = VaultItem(kind: .card)
        let orig = VaultItem.editDraft(card)
        card.fields = [.init(label: "Number", value: "", secret: true)]   // blank starter fields are not a change
        XCTAssertEqual(VaultItem.editDraft(card), orig)
    }
}

/// Home list sorting, collections and "Open Website".
final class HomeIndexTests: XCTestCase {
    private let now = Date()
    private func item(_ title: String, used: Double? = nil, changed: Double = 0, collection: String = "", password: String? = nil) -> VaultItem {
        var it = VaultItem(title: title, username: "u", password: password ?? "\(title)-strong-Pass-8812-quartz", urls: ["\(title.lowercased()).example.com"])
        it.lastUsed = used.map { now.addingTimeInterval(-$0) }
        it.modified = now.addingTimeInterval(-changed)
        it.collection = collection
        return it
    }

    func testSortOrders() {
        let items = [item("Bravo", used: 10, changed: 300), item("alpha", changed: 100), item("Charlie", used: 5, changed: 200)]
        XCTAssertEqual(ItemSort.name.sorted(items).map(\.title), ["alpha", "Bravo", "Charlie"])
        XCTAssertEqual(ItemSort.recentlyUsed.sorted(items).map(\.title), ["Charlie", "Bravo", "alpha"], "never used goes last")
        XCTAssertEqual(ItemSort.recentlyChanged.sorted(items).map(\.title), ["alpha", "Charlie", "Bravo"])
    }

    func testIndexFiltersAndFlags() {
        let items = [item("Bravo", collection: "Work"), item("alpha", collection: " Home "), item("Charlie", password: "password1"), item("Delta", used: 1)]
        let index = HomeIndex(items, breached: [])
        XCTAssertEqual(index.collections, ["Home", "Work"])
        XCTAssertEqual(index.items(sort: .name, collection: "Home", query: "").map(\.title), ["alpha"])
        XCTAssertEqual(index.items(sort: .name, collection: nil, query: "char").map(\.title), ["Charlie"])
        XCTAssertEqual(index.attention, [items[2].id], "weak password flagged")
        XCTAssertEqual(index.recent.map(\.title), ["Delta"])
    }

    func testWebsiteURLOnlyOpensWebAddresses() {
        XCTAssertEqual(VaultItem(urls: ["github.com"]).websiteURL?.absoluteString, "https://github.com")
        XCTAssertEqual(VaultItem(urls: ["app:com.example.app", "http://10.0.0.1/admin"]).websiteURL?.absoluteString, "http://10.0.0.1/admin")
        XCTAssertNil(VaultItem(urls: ["javascript:alert(1)"]).websiteURL)
        XCTAssertNil(VaultItem(urls: ["file:///etc/passwd"]).websiteURL)
        XCTAssertNil(VaultItem(urls: ["app:com.example.app"]).websiteURL)
        XCTAssertNil(VaultItem(urls: []).websiteURL)
    }
}
