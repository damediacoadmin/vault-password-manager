import SwiftUI

/// The "Instrument" look: near-black, graphite surfaces, amber accent.
/// Shared by the iPhone app, the AutoFill extension and the Mac app.
///
/// On iPhone the interface type is San Francisco with Dynamic Type, and IBM Plex Mono is kept for the
/// things you read character by character: passwords, one-time codes, card numbers, recovery codes.
/// On the Mac the original Plex Sans look is unchanged.
enum Ink {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.055)        // #0B0C0E
    static let panel = Color(red: 0.071, green: 0.078, blue: 0.094)     // #121418
    static let panelHi = Color(red: 0.106, green: 0.118, blue: 0.137)   // #1B1E23
    /// Grouped row surface on iPhone, one step up from the background.
    static let row = Color(red: 0.086, green: 0.094, blue: 0.11)        // #16181C
    static let line = Color(red: 0.165, green: 0.176, blue: 0.2)        // #2A2D33, dividers only
    /// Borders of controls you type in or switch (fields, toggles): at least 3:1 against bg and panel.
    /// With Increase Contrast it becomes `controlHigh`.
    static let control = adaptive(Color(red: 0.384, green: 0.4, blue: 0.431), high: controlHigh)     // #62666E
    static let controlHigh = Color(red: 0.6, green: 0.616, blue: 0.651) // #999DA6, Increase Contrast
    static let mutedHigh = Color(red: 0.78, green: 0.77, blue: 0.745)   // #C7C4BE, Increase Contrast
    static let text = Color(red: 0.91, green: 0.902, blue: 0.882)       // #E8E6E1
    /// Secondary text. With Increase Contrast it is as bright as `mutedHigh`.
    static let mid = adaptive(Color(red: 0.659, green: 0.647, blue: 0.62), high: Color(red: 0.8, green: 0.79, blue: 0.765))   // #A8A59E
    #if os(iOS)
    static let muted = adaptive(Color(red: 0.62, green: 0.608, blue: 0.58), high: mutedHigh)       // #9E9B94, a touch lighter on iPhone
    #else
    static let muted = adaptive(Color(red: 0.557, green: 0.545, blue: 0.518), high: mutedHigh)     // #8E8B84
    #endif
    static let amber = Color(red: 0.949, green: 0.647, blue: 0.255)     // #F2A541
    static let amberFill = Color(red: 0.118, green: 0.09, blue: 0.051)  // #1E170D
    static let amberLine = Color(red: 0.361, green: 0.263, blue: 0.125) // #5C4320
    static let red = Color(red: 1, green: 0.541, blue: 0.478)           // #FF8A7A
    static let green = Color(red: 0.55, green: 0.78, blue: 0.56)        // #8CC78F, "all good" only

    /// A color that switches to `high` when the system's Increase Contrast setting is on.
    static func adaptive(_ normal: Color, high: Color) -> Color {
        #if os(iOS)
        let n = UIColor(normal), h = UIColor(high)
        return Color(uiColor: UIColor { $0.accessibilityContrast == .high ? h : n })
        #else
        let n = NSColor(normal), h = NSColor(high)
        return Color(nsColor: NSColor(name: nil) { app in
            app.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua]) != nil ? h : n
        })
        #endif
    }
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
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(color)
        #else
        Text(text.uppercased()).font(.mono(11, .medium, relativeTo: .caption2)).tracking(1.2).foregroundStyle(color)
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
                Text(label).font(.body).foregroundStyle(Ink.text)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Ink.muted) }
            }
        }
        .tint(Ink.amber)
        #else
        Button { isOn.toggle() } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.plex(16)).foregroundStyle(Ink.text)
                    if let detail { Text(detail).font(.plex(13)).foregroundStyle(Ink.muted) }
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
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        #endif
    }
}

/// Amber primary / outlined secondary buttons.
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
            .padding(.horizontal, 16)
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
        Text(text).font(.mono(11, .medium, relativeTo: .caption2))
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
            Text(title).font(.body.weight(color == Ink.amber ? .semibold : .regular)).foregroundStyle(color)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 8).frame(minHeight: 44)
            #else
            Text(title.uppercased()).font(.mono(12, .medium)).tracking(1).foregroundStyle(color)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).frame(minHeight: 44)
            #endif
        }
        .buttonStyle(.plain)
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
                let isIndex = i == 0 && index != nil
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
