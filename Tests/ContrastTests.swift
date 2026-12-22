import XCTest
import SwiftUI
@testable import Vault

/// Control borders reach 3:1 against every surface they sit on (WCAG 1.4.11), and Increase Contrast
/// makes borders and quiet text stronger still.
final class ContrastTests: XCTestCase {
    /// Every check runs in Vault's dark look and again in the Light appearance.
    private var light = false
    private func luminance(_ c: Color, high: Bool = false) -> Double {
        let dark = !light
        let traits = UITraitCollection { t in
            t.accessibilityContrast = high ? .high : .normal
            t.userInterfaceStyle = dark ? .dark : .light
        }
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

    func testLightAppearancePassesTheSameChecks() {
        light = true
        testControlBordersAreAtLeastThreeToOne()
        testIncreaseContrastBrightensMutedText()
        testAllTextColorsReadOnEverySurface()
        XCTAssertLessThan(luminance(Ink.text), luminance(Ink.bg), "light really is light: dark text on a pale page")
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
        XCTAssertGreaterThanOrEqual(ratio(Ink.muted, Ink.bg, high: true), 7.0, light ? "light" : "dark")
    }

    /// Every text color on every surface text sits on reaches 4.5:1 (WCAG 1.4.3), with and without
    /// Increase Contrast. Apple's screenshot-based audit flags thin, letter-spaced mono captions as
    /// low contrast; this checks the real color values instead.
    func testAllTextColorsReadOnEverySurface() {
        let texts: [(String, Color)] = [("text", Ink.text), ("mid", Ink.mid), ("muted", Ink.muted), ("amber", Ink.amber),
                                         ("red", Ink.red), ("green", Ink.green)]
        let surfaces: [(String, Color)] = [("bg", Ink.bg), ("panel", Ink.panel), ("row", Ink.row), ("panelHi", Ink.panelHi),
                                            ("amberFill", Ink.amberFill)]
        for (tn, t) in texts {
            for (sn, s) in surfaces {
                XCTAssertGreaterThanOrEqual(ratio(t, s), 4.5, "\(tn) on \(sn)")
                XCTAssertGreaterThanOrEqual(ratio(t, s, high: true), 4.5, "\(tn) on \(sn), Increase Contrast")
            }
        }
        XCTAssertGreaterThanOrEqual(ratio(Ink.bg, Ink.amber), 4.5, "dark text on the amber button")
    }
}
