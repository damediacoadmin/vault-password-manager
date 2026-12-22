import XCTest

/// Speed with a 5,000-item throwaway vault on the simulator: opening the app, unlocking, scrolling.
/// Prints PERF lines; the limits are loose and only catch clear regressions.
final class PerformanceUITests: XCTestCase {
    private func app(_ args: [String]) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchEnvironment["VAULT_TEST_MODE"] = "1"
        a.launchArguments = args + ["-nocover"]
        return a
    }

    private func ms(_ since: Date) -> Double { Date().timeIntervalSince(since) * 1000 }

    func testFiveThousandItems() {
        // Seed once, locked, then measure as a person would see it.
        let seed = app(["-demo", "-demoCount", "5000", "-locked"])
        seed.launch()
        XCTAssertTrue(seed.secureTextFields.firstMatch.waitForExistence(timeout: 60), "seeded and locked")
        seed.terminate()

        let a = app([])
        var t = Date()
        a.launch()
        XCTAssertTrue(a.secureTextFields.firstMatch.waitForExistence(timeout: 30))
        let launchMs = ms(t)

        a.secureTextFields.firstMatch.tap()
        a.secureTextFields.firstMatch.typeText("demo-only-not-real-0")
        t = Date()
        a.buttons["Unlock"].tap()
        let firstRow = a.staticTexts["Favorites"]
        XCTAssertTrue(firstRow.waitForExistence(timeout: 30), "the list appears after unlock")
        let unlockMs = ms(t)

        let list = a.collectionViews.firstMatch.exists ? a.collectionViews.firstMatch : a.tables.firstMatch
        // Scrolling smoothness: the system's hitch measurement over fast flicks (Xcode prints
        // "Hitch Time Ratio" and "Frame Rate"; lower hitch ratio is smoother, under 5 ms/s is good).
        let opts = XCTMeasureOptions(); opts.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: opts) {
            list.swipeUp(velocity: .fast)
            list.swipeUp(velocity: .fast)
        }
        t = Date()
        let search = a.searchFields.firstMatch
        search.tap(); search.typeText("orbit harbor 3")
        XCTAssertTrue(a.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'orbit harbor 3'")).firstMatch.waitForExistence(timeout: 10))
        let searchMs = ms(t)

        print(String(format: "PERF ui cold launch to lock screen: %.0f ms", launchMs))
        print(String(format: "PERF ui unlock to list (5,011 items): %.0f ms", unlockMs))
        print(String(format: "PERF ui type a search and see a match (includes the test typing): %.0f ms", searchMs))
        XCTAssertLessThan(unlockMs, 8_000)
        XCTAssertLessThan(launchMs, 8_000)
        a.terminate()
    }
}
