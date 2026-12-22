import XCTest
@testable import Vault

/// Speed and memory with a 5,000-item throwaway vault. Prints the numbers (PERF lines) and fails only
/// on clear regressions, so the limits are loose: the numbers themselves are what to read.
final class PerformanceTests: XCTestCase {
    @MainActor
    func testFiveThousandItems() async throws {
        Lockout.reset()
        let r = try await PerfProbe.run(count: 5_000)
        for (name, v) in r { print(String(format: "PERF %@: %.1f", name, v)) }
        let m = Dictionary(uniqueKeysWithValues: r)
        XCTAssertLessThan(m["unlock with master password"] ?? .infinity, 5_000)
        XCTAssertLessThan(m["build home list (sort, collections, health)"] ?? .infinity, 2_000)
        XCTAssertLessThan(m["search as you type (\"orb\")"] ?? .infinity, 100)
        XCTAssertLessThan(m["save one edit"] ?? .infinity, 1_000)
    }
}
