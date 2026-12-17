import XCTest
import SwiftUI
@testable import Vault

/// Control borders reach 3:1 against every surface they sit on (WCAG 1.4.11), and Increase Contrast
/// makes borders and quiet text stronger still.
final class ContrastTests: XCTestCase {
    private func luminance(_ c: Color, high: Bool = false) -> Double {
        let traits = UITraitCollection(accessibilityContrast: high ? .high : .normal)
        let ui = UIColor(c).resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    private func ratio(_ a: Color, _ b: Color, high: Bool = false) -> Double {
        let x = luminance(a, high: high), y = luminance(b, high: high)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    func testControlBordersAreAtLeastThreeToOne() {
        for surface in [Ink.bg, Ink.panel, Ink.row] {
            XCTAssertGreaterThanOrEqual(ratio(Ink.control, surface), 3.0)
            XCTAssertGreaterThanOrEqual(ratio(Ink.control, surface, high: true), 4.5, "Increase Contrast")
        }
        XCTAssertLessThan(ratio(Ink.line, Ink.bg), 3.0, "dividers stay quiet; they are not control borders")
    }

    func testIncreaseContrastBrightensMutedText() {
        XCTAssertGreaterThan(ratio(Ink.muted, Ink.bg, high: true), ratio(Ink.muted, Ink.bg))
        XCTAssertGreaterThanOrEqual(ratio(Ink.muted, Ink.bg), 4.5, "muted text is readable even without it")
        XCTAssertGreaterThanOrEqual(ratio(Ink.muted, Ink.bg, high: true), 7.0)
    }
}
