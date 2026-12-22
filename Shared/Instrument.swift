import SwiftUI

/// The "Instrument" look: near-black, graphite surfaces, amber accent.
/// Shared by the iPhone app, the AutoFill extension and the Mac app.
///
/// On iPhone the interface type is San Francisco with Dynamic Type, and IBM Plex Mono is kept for the
/// things you read character by character: passwords, one-time codes, card numbers, recovery codes.
/// On the Mac the original Plex Sans look is unchanged.
enum Ink {
    // Each color has a dark value (Vault's own look) and a light one, for the Light or Match System
    // appearance in Settings. Light values meet the same contrast as the dark ones (ContrastTests).
    static let bg = pair(0x0B0C0E, 0xF3F1EC)
    static let panel = pair(0x121418, 0xFFFFFF)
    static let panelHi = pair(0x1B1E23, 0xE8E5DE)
    /// Grouped row surface on iPhone, one step up from the background.
    static let row = pair(0x16181C, 0xFFFFFF)
    static let line = pair(0x2A2D33, 0xDCD8CF)                  // dividers only
    /// Borders of controls you type in or switch (fields, toggles): at least 3:1 against bg and panel.
    /// Stronger with Increase Contrast.
    static let control = pair(0x62666E, 0x7D7970, darkHigh: 0x999DA6, lightHigh: 0x57544D)
    static let controlHigh = pair(0x999DA6, 0x57544D)
    static let mutedHigh = pair(0xC7C4BE, 0x45423C)
    static let text = pair(0xE8E6E1, 0x1B1C1F)
    /// Secondary text. With Increase Contrast it is as strong as `mutedHigh`.
    static let mid = pair(0xA8A59E, 0x57534C, darkHigh: 0xCCC9C3, lightHigh: 0x3F3C36)
    #if os(iOS)
    static let muted = pair(0x9E9B94, 0x625F58, darkHigh: 0xC7C4BE, lightHigh: 0x45423C)   // a touch lighter on iPhone
    #else
    static let muted = pair(0x8E8B84, 0x625F58, darkHigh: 0xC7C4BE, lightHigh: 0x45423C)
    #endif
    /// The accent: text, icons and the primary button's fill (with `bg` as its text).
    static let amber = pair(0xF2A541, 0x8A4F00)
    static let amberFill = pair(0x1E170D, 0xFAEBD5)
    static let amberLine = pair(0x5C4320, 0xE0B877)
    static let red = pair(0xFF8A7A, 0xB42318)
    static let green = pair(0x8CC78F, 0x2F6B33)                // "all good" only
    /// The knob of a switch that is on, sitting on the amber track.
    static let knobOn = pair(0xE8E6E1, 0xFFFFFF)

    private static func rgb(_ hex: Int) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
    }

    /// A color with dark and light values, and optional stronger ones for Increase Contrast.
    static func pair(_ dark: Int, _ light: Int, darkHigh: Int? = nil, lightHigh: Int? = nil) -> Color {
        #if os(iOS)
        func ui(_ h: Int) -> UIColor { let c = rgb(h); return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1) }
        let d = ui(dark), l = ui(light), dh = ui(darkHigh ?? dark), lh = ui(lightHigh ?? light)
        return Color(uiColor: UIColor { t in
            let high = t.accessibilityContrast == .high
            return t.userInterfaceStyle == .light ? (high ? lh : l) : (high ? dh : d)
        })
        #else
        func ns(_ h: Int) -> NSColor { let c = rgb(h); return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1) }
        let d = ns(dark), l = ns(light), dh = ns(darkHigh ?? dark), lh = ns(lightHigh ?? light)
        return Color(nsColor: NSColor(name: nil) { app in
            switch app.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua]) {
            case .aqua?: return l
            case .accessibilityHighContrastAqua?: return lh
            case .accessibilityHighContrastDarkAqua?: return dh
            default: return d
            }
        })
        #endif
    }

    /// A color that switches to `high` when the system's Increase Contrast setting is on.
    static func adaptive(_ normal: Color, high: Color) -> Color {
        #if os(iOS)
        let n = UIColor(normal), h = UIColor(high)
        return Color(uiColor: UIColor { $0.accessibilityContrast == .high ? h.resolvedColor(with: $0) : n.resolvedColor(with: $0) })
        #else
        let n = NSColor(normal), h = NSColor(high)
        return Color(nsColor: NSColor(name: nil) { app in
            app.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua]) != nil ? h : n
        })
        #endif
    }
}

/// Applies the appearance chosen in Settings, and follows changes to it at once.
struct VaultAppearance: ViewModifier {
    @AppStorage(Appearance.key) private var raw = Appearance.dark.rawValue
    func body(content: Content) -> some View { content.preferredColorScheme((Appearance(rawValue: raw) ?? .dark).scheme) }
}

extension View {
    func vaultAppearance() -> some View { modifier(VaultAppearance()) }
}

/// Dark (Vault's own look), Light, or whatever the device uses. Stored on this device only.
enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    static let key = "appearance"
    var title: String { switch self { case .dark: String(localized: "Dark"); case .light: String(localized: "Light"); case .system: String(localized: "Match System") } }
    var scheme: ColorScheme? { switch self { case .dark: .dark; case .light: .light; case .system: nil } }
    static var current: Appearance { Appearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .dark }
}

extension View {
    /// The border every text field and switch gets: at least 3:1 against Vault's backgrounds, stronger
    /// with Increase Contrast.
    func controlBorder(_ radius: CGFloat = 6) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Ink.control, lineWidth: 1))
    }
}

extension Font {
    /// Interface text. iPhone: San Francisco at the matching Dynamic Type style. Mac: IBM Plex Sans.
    static func plex(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        #if os(iOS)
        return .system(textStyle(for: size)).weight(weight)
        #else
        return .custom("IBMPlexSans-Regular", size: size, relativeTo: style).weight(weight)
        #endif
    }
    /// Secrets and codes: IBM Plex Mono everywhere.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight == .regular ? "IBMPlexMono-Regular" : "IBMPlexMono-Medium", size: size, relativeTo: style)
    }

    #if os(iOS)
    static func textStyle(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case 32...: return .largeTitle
        case 27..<32: return .title
        case 22..<27: return .title2
        case 19..<22: return .title3
        case 17..<19: return .body
        case 16..<17: return .callout
        case 14.5..<16: return .subheadline
        case 13..<14.5: return .footnote
        case 12..<13: return .caption
        default: return .caption2
        }
    }
    #endif
}

/// Small section label: "Username", "Recent".
struct Eyebrow: View {
    let text: String
    var color: Color = Ink.muted
    init(_ text: String, color: Color = Ink.muted) { self.text = text; self.color = color }
    var body: some View {
        #if os(iOS)
        Text(LocalizedStringKey(text)).font(.footnote.weight(.medium)).foregroundStyle(color)
        #else
        Text(LocalizedStringKey(text)).textCase(.uppercase).font(.mono(11, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(color)
        #endif
    }
}

#if os(iOS)
private let panelRadius: CGFloat = 12
#else
private let panelRadius: CGFloat = 6
#endif

/// Bordered graphite panel.
struct Panel<Content: View>: View {
    var fill: Color = Ink.panel
    var stroke: Color = Ink.line
    @ViewBuilder var content: Content
    var body: some View {
        #if os(iOS)
        content
            .background(fill == Ink.panel ? Ink.row : fill, in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
            .overlay {
                if stroke != Ink.line { RoundedRectangle(cornerRadius: panelRadius, style: .continuous).stroke(stroke, lineWidth: 1) }
            }
        #else
        content
            .background(fill, in: RoundedRectangle(cornerRadius: panelRadius))
            .overlay(RoundedRectangle(cornerRadius: panelRadius).stroke(stroke, lineWidth: 1))
        #endif
    }
}

struct Hairline: View {
    var body: some View {
        #if os(iOS)
        Rectangle().fill(Ink.line).frame(height: 0.5)
        #else
        Rectangle().fill(Ink.line).frame(height: 1)
        #endif
    }
}

/// On/off switch. iPhone: the system switch in amber. Mac: the square Instrument switch.
struct InkToggle: View {
    @Binding var isOn: Bool
    let label: String
    var detail: String?
    var body: some View {
        #if os(iOS)
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(label)).font(.body).foregroundStyle(Ink.text)
                if let detail { Text(LocalizedStringKey(detail)).font(.footnote).foregroundStyle(Ink.muted) }
            }
        }
        .tint(Ink.amber)
        #else
        Button { isOn.toggle() } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(label)).font(.plex(16)).foregroundStyle(Ink.text)
                    if let detail { Text(LocalizedStringKey(detail)).font(.plex(13)).foregroundStyle(Ink.muted) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(isOn ? Ink.amber : Ink.panel)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(isOn ? Ink.amber : Ink.control))
                    RoundedRectangle(cornerRadius: 2).fill(isOn ? Ink.bg : Ink.muted).frame(width: 22, height: 22).padding(3)
                }
                .frame(width: 50, height: 30)
                .animation(.easeOut(duration: 0.15), value: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LocalizedStringKey(label))
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        #endif
    }
}

/// Amber primary / outlined secondary buttons.
/// A text-only button (an amber link line) whose whole 44 pt row is tappable, not just the words.
struct TextLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LinkBody(configuration: configuration) }
    private struct LinkBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.6 : 1)
        }
    }
}

struct InkButtonStyle: ButtonStyle {
    enum Kind { case primary, accentOutline, secondary, destructive }
    var kind: Kind = .secondary
    var height: CGFloat = 48
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity).frame(minHeight: max(height, 50))
            .foregroundStyle(isEnabled ? fg : Ink.muted)
            .background(isEnabled ? bg : Ink.panelHi, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                if kind == .accentOutline {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Ink.amberLine, lineWidth: 1)
                }
            }
            .opacity(isEnabled && configuration.isPressed ? 0.7 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        #else
        configuration.label
            .font(.plex(16, kind == .primary ? .semibold : .medium))
            .frame(maxWidth: .infinity).frame(height: height)
            .foregroundStyle(fg)
            .background(bg, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(stroke, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
        #endif
    }

    private var fg: Color {
        switch kind { case .primary: return Ink.bg; case .accentOutline: return Ink.amber; case .secondary: return Ink.text; case .destructive: return Ink.red }
    }
    private var bg: Color {
        #if os(iOS)
        switch kind { case .primary: return Ink.amber; case .accentOutline: return Ink.amberFill; case .secondary: return Ink.panelHi; case .destructive: return Ink.row }
        #else
        switch kind { case .primary: return Ink.amber; case .accentOutline: return Ink.amberFill; case .secondary: return Ink.panel; case .destructive: return .clear }
        #endif
    }
    private var stroke: Color {
        switch kind { case .primary, .accentOutline: return Ink.amber; default: return Ink.line }
    }
}

/// "2FA" / "REUSED" tags in rows.
struct Tag: View {
    let text: String
    var solid = true
    var body: some View {
        Text(LocalizedStringKey(text)).font(.mono(11, .medium, relativeTo: .caption2))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(solid ? Ink.bg : Ink.amber)
            .background(solid ? Ink.amber : .clear, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(solid ? .clear : Ink.amberLine))
    }
}

/// 30 segments that drain as the one-time code ages.
struct CodeTicks: View {
    let left: Int
    let period: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<period, id: \.self) { i in
                Rectangle().fill(i < left ? Ink.amber : Ink.line).frame(height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Text button: Copy, Show, Edit. Mono caps on the Mac, plain San Francisco on iPhone.
struct CapsButton: View {
    let title: String
    var color: Color = Ink.amber
    let action: () -> Void
    init(_ title: String, color: Color = Ink.amber, action: @escaping () -> Void) { self.title = title; self.color = color; self.action = action }
    var body: some View {
        Button(action: action) {
            #if os(iOS)
            Text(LocalizedStringKey(title)).font(.body.weight(color == Ink.amber ? .semibold : .regular)).foregroundStyle(color)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 8).frame(minHeight: 44)
            #else
            Text(verbatim: Bundle.main.localizedString(forKey: title, value: title, table: nil).uppercased()).font(.mono(12, .medium)).tracking(1).foregroundStyle(color)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).frame(minHeight: 44)
            #endif
        }
        .buttonStyle(.plain)
        // Drawn in capitals on the Mac; read in ordinary case, so VoiceOver says a word, not letters.
        .accessibilityLabel(LocalizedStringKey(title))
    }
}

/// The Vault mark from the app icon: a ring of ticks with one amber index and a centre dot.
/// `progress` lights the ticks clockwise from the top (1 = all lit), so the same mark works as a timer.
struct DialMark: View {
    var ticks = 24
    var progress: Double = 1
    var lit: Color = Ink.muted
    var unlit: Color = Ink.line
    var index: Color? = Ink.amber
    var showsCenter = true
    /// Tick thickness as a share of the mark's size. Large hero dials read better a little lighter.
    var weight: CGFloat = 0.045
    /// How far in the index tick reaches (share of the inner radius): long on big marks so it reads as a pointer.
    var indexReach: CGFloat = 0.66
    /// Which tick is the index (0 is twelve o'clock). Site tiles turn it so look-alike letters still differ.
    var indexAt = 0

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = side / 2
            let inner = outer * 0.74
            let w = max(1.5, side * weight)
            let litCount = Int((Double(ticks) * progress).rounded(.up))
            for i in 0..<ticks {
                let a = Double(i) / Double(ticks) * 2 * .pi - .pi / 2
                let isIndex = i == indexAt % ticks && index != nil
                let r0 = isIndex ? inner * indexReach : inner
                var p = Path()
                p.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
                p.addLine(to: CGPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
                let color: Color = isIndex ? index! : (i < litCount ? lit : unlit)
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: isIndex ? w * 1.25 : w, lineCap: .round))
            }
            if showsCenter {
                let ring = outer * 0.3
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - ring, y: c.y - ring, width: ring * 2, height: ring * 2)),
                           with: .color(Ink.text), lineWidth: w * 1.1)
                let dot = outer * 0.12
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - dot, y: c.y - dot, width: dot * 2, height: dot * 2)), with: .color(Ink.amber))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
