import XCTest
@testable import Vault

/// Editing a login's website must keep its other websites and its app links.
@MainActor
final class EditURLTests: XCTestCase {
    func testEditingPrimaryWebsiteKeepsTheRest() {
        let it = VaultItem(kind: .login, title: "Shop", urls: ["shop.example", "login.shop.example", "app:com.example.shop"])
        XCTAssertEqual(it.websiteURLs, ["shop.example", "login.shop.example"])
        XCTAssertEqual(it.appURLs, ["app:com.example.shop"])
        var rows = EditableURL.rows(for: it)
        rows[0].text = "new.shop.example"
        XCTAssertEqual(VaultItem.combinedURLs(websites: rows.map(\.text), apps: it.appURLs),
                       ["new.shop.example", "login.shop.example", "app:com.example.shop"])
    }

    func testAddRemoveTrimAndDeduplicate() {
        XCTAssertEqual(VaultItem.combinedURLs(websites: [" a.example ", "", "A.example", "b.example"], apps: ["app:x.y", "app:"]),
                       ["a.example", "b.example", "app:x.y"])
        XCTAssertEqual(EditableURL.rows(for: VaultItem(kind: .login, urls: ["app:only.app"])).map(\.text), [""])
        XCTAssertEqual(VaultItem.combinedURLs(websites: [""], apps: ["app:only.app"]), ["app:only.app"])
    }

    func testStoreKeepsEveryURLAfterEdit() throws {
        let store = VaultStore()
        store.eraseEverything()
        _ = try store.create(master: "test-only-url-edit-pw", useBiometrics: false)
        store.finishSetup()
        defer { store.eraseEverything() }
        var it = VaultItem(kind: .login, title: "Shop", username: "me", password: "p",
                           urls: ["shop.example", "login.shop.example", "app:com.example.shop"])
        store.upsert(it)
        var rows = EditableURL.rows(for: it)
        rows[0].text = "www.shop.example"
        it.urls = VaultItem.combinedURLs(websites: rows.map(\.text), apps: it.appURLs)
        store.upsert(it)
        store.lock()
        let reopened = VaultStore()
        try reopened.unlock(master: "test-only-url-edit-pw")
        XCTAssertEqual(reopened.items.first?.urls, ["www.shop.example", "login.shop.example", "app:com.example.shop"])
    }
}
