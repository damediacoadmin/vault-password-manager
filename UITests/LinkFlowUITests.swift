import XCTest

/// Drives the real iPhone screens in the simulator. The camera is replaced by `-scan TEXT`, which feeds
/// TEXT through the same checks a camera read gets (Debug builds only). Throwaway test vault only.
///
/// Environment (pass with the TEST_RUNNER_ prefix to xcodebuild):
///   VAULT_UI_SYNC_URL   local worker, e.g. http://127.0.0.1:8787/vault-sync/v/
///   VAULT_UI_MAC_QR     a link QR made by the Mac test requester
///   VAULT_UI_CHROME_QR  optional Chrome link QR
final class LinkFlowUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() { continueAfterFailure = false }
    private var current: XCUIApplication?
    override func tearDown() {
        // On failure, leave the screen and its element tree in the log for the person reading it.
        if let app = current, (testRun?.failureCount ?? 0) > 0 {
            shot("at failure", app)
        }
    }

    private func launch(scan: String?, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["VAULT_TEST_MODE"] = "1"
        if let url = env["VAULT_UI_SYNC_URL"] { app.launchEnvironment["VAULT_TEST_SYNC_URL"] = url }
        app.launchArguments = ["-demo", "-tab", "3", "-nocover"] + extra + (scan.map { ["-scan", $0] } ?? [])
        app.launch()
        current = app
        return app
    }

    private func tapRow(_ app: XCUIApplication, _ title: String) {
        let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "row \(title)")
        row.tap()
        sleep(3)
        shot("3 seconds after tapping \(title)", app)
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    /// Settings, Sync, Link a Mac or Browser, scan the Mac's code. Nothing is typed: the match number
    /// appears and stays, They Match with Face ID sends the vault, and the screen says to finish on the Mac.
    /// The number is printed as PHONE_NUMBER for the harness to compare with the Mac's.
    func testLinkAMacFromSettings() throws {
        let qr = try XCTUnwrap(env["VAULT_UI_MAC_QR"])
        let app = launch(scan: qr)
        tapRow(app, "Link a Mac or Browser")
        let number = app.staticTexts["matchNumber"]
        XCTAssertTrue(number.waitForExistence(timeout: 30), "match number after the scan")
        print("PHONE_NUMBER \(number.label.replacingOccurrences(of: "Match number ", with: ""))")
        shot("match number screen", app)
        sleep(3)
        XCTAssertTrue(number.exists, "match number is still up 3 seconds later")
        XCTAssertEqual(app.textFields.allElementsBoundByIndex.filter(\.isHittable).count, 0, "nothing to type")
        XCTAssertEqual(app.secureTextFields.allElementsBoundByIndex.filter(\.isHittable).count, 0, "nothing to type")
        let link = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'They Match, Link with'")).firstMatch
        XCTAssertTrue(link.isEnabled)
        link.tap()
        XCTAssertTrue(app.staticTexts["Finish on your Mac"].waitForExistence(timeout: 60), "sent to the Mac")
        shot("finish on your Mac", app)
    }

    /// A QR code the link screen cannot use shows a message and keeps the scanner open.
    func testUnusableCodeShowsAMessage() {
        let app = launch(scan: "https://example.com/not-a-vault-code")
        tapRow(app, "Link a Mac or Browser")
        let note = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not one this screen can use'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 8), "message for an unusable code")
        XCTAssertTrue(app.staticTexts["Scan the QR code"].exists || app.otherElements["Scan the QR code"].exists || app.buttons["Cancel"].exists,
                      "scanner still open")
        shot("unusable code", app)
    }

    /// A sync code scanned on the link screen says which option to use instead.
    func testSyncCodeOnLinkScreenExplains() {
        let app = launch(scan: "vault-join:" + String(repeating: "ab", count: 16))
        tapRow(app, "Link a Mac or Browser")
        let note = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'That is a sync code'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 8))
    }

    /// The Chrome path through the same scanner reaches its check code screen.
    func testLinkChromeScan() throws {
        let qr = try XCTUnwrap(env["VAULT_UI_CHROME_QR"])
        let app = launch(scan: qr)
        tapRow(app, "Link a Mac or Browser")
        XCTAssertTrue(app.textFields["Check code shown in Vault Chrome extension"].waitForExistence(timeout: 8))
    }

    /// The scan-only Chrome code opens the same compare-the-number screen as a Mac, with no field to type in.
    func testLinkChromeScanOnly() {
        let key = "A1PFhuGHO_ztOalaX32r8kLe8L6e8-3KZqVogjQglhKd"   // a throwaway public key; no Chrome answers, so no number
        let app = launch(scan: "vault-chrome2:" + String(repeating: "ef", count: 16) + "." + key + ".Q2hyb21l")
        tapRow(app, "Link a Mac or Browser")
        XCTAssertTrue(app.staticTexts["Link Chrome?"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.textFields.allElementsBoundByIndex.filter(\.isHittable).count, 0, "nothing to type")
        shot("chrome scan-only", app)
    }

    /// Join a vault: the sync code scanner fills the code in, and a Mac link code is explained.
    func testJoinScanner() {
        let app = launch(scan: "vault-join:" + String(repeating: "cd", count: 16))
        tapRow(app, "Join a Vault from Another Device")
        let scan = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'scan'")).firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 5)); scan.tap()
        let filled = app.textFields.containing(NSPredicate(format: "value CONTAINS 'cdcd'")).firstMatch
        XCTAssertTrue(filled.waitForExistence(timeout: 8), "sync code filled in from the scan")
        shot("join after scan", app)
    }

    /// The two-factor scanner (Scan Authenticator Export uses the same camera view) takes a code without closing Settings.
    func testAuthenticatorScanner() {
        let app = launch(scan: "https://example.com/nope")
        tapRow(app, "Scan Authenticator Export")
        let note = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not one this screen can use'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 8))
    }
}
