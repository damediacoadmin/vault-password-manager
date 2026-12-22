import SwiftUI
import UIKit

/// Vault's own controls, drawn in the Instrument look instead of the stock iOS ones.

/// On/off switch: amber track when on, a hairline track when off. Applied app-wide.
struct InkSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? Ink.amber : Ink.bg)
                        .overlay(Capsule().stroke(configuration.isOn ? Ink.amber : Ink.control, lineWidth: 1))
                    Circle().fill(configuration.isOn ? Ink.knobOn : Ink.mid)
                        .frame(width: 22, height: 22).padding(4)
                }
                .frame(width: 52, height: 30)
                .animation(.snappy(duration: 0.18), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// Segmented choice: an amber-ringed plate slides between options on a hairline track.
struct InkSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let title: (T) -> String
    @Namespace private var ns
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the accessibility text sizes the choices keep their full names and scroll sideways.
        if typeSize.isAccessibilitySize && options.count <= 3 {
            // Two or three choices: stacked, full width, nothing cut off or scrolled away.
            VStack(spacing: 0) {
                ForEach(options, id: \.self) { o in
                    let on = o == selection
                    Button { selection = o } label: {
                        HStack(spacing: 12) {
                            Text(LocalizedStringKey(title(o))).font(.subheadline.weight(.semibold))
                                .foregroundStyle(on ? Ink.amber : Ink.mid)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if on { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(Ink.amber).accessibilityHidden(true) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
                }
            }
            .segmentTrack()
        } else if typeSize.isAccessibilitySize {
            // More choices than fit: one full-width row showing the current choice; tap it for the
            // list. Every choice stays reachable without sideways scrolling, and nothing is cut off.
            Menu {
                Picker(selection: $selection) {
                    ForEach(options, id: \.self) { Text(title($0)).tag($0) }
                } label: { EmptyView() }
            } label: {
                HStack(spacing: 12) {
                    Text(title(selection)).font(.subheadline.weight(.semibold)).foregroundStyle(Ink.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(Ink.muted)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .segmentTrack()
            .accessibilityLabel("Show")
            .accessibilityValue(title(selection))
        } else {
            row(fill: true)
        }
    }

    private func row(fill: Bool) -> some View {
        HStack(spacing: 0) { buttons(fill: fill, wrap: false) }.segmentTrack()
    }

    @ViewBuilder private func buttons(fill: Bool, wrap: Bool) -> some View {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { withAnimation(.snappy(duration: 0.22)) { selection = o } } label: {
                    Text(LocalizedStringKey(title(o)))
                        // Stacked at the largest sizes: one weight, so the label never changes size when picked.
                        .font(.subheadline.weight(on || wrap ? .semibold : .regular))
                        .foregroundStyle(on ? Ink.amber : Ink.mid)
                        // Scrolling sideways (largest text): full size, never shrunk or squeezed.
                        .lineLimit(wrap ? nil : 1).minimumScaleFactor(wrap || !fill ? 1 : 0.8)
                        .fixedSize(horizontal: !fill, vertical: wrap || !fill)
                        .padding(.horizontal, fill ? 0 : 14).padding(.vertical, wrap ? 6 : 0)
                        .frame(maxWidth: fill ? .infinity : nil, minHeight: 44)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.amberFill)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Ink.amberLine, lineWidth: 1))
                                    .matchedGeometryEffect(id: "plate", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
            }
    }
}

private extension View {
    /// The hairline track behind the segmented choices.
    func segmentTrack() -> some View {
        padding(.vertical, 3).padding(.horizontal, 4)
            .background(Ink.row.opacity(0.7), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// A number picked on a row of ticks, like the marks on a dial. Drag or tap along it; VoiceOver adjusts it.
struct TickSlider: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(label)).foregroundStyle(Ink.text)
                Spacer()
                Text("\(value)").font(.mono(17, .medium, relativeTo: .body)).monospacedDigit().foregroundStyle(Ink.amber)
                    .contentTransition(.numericText())
            }
            GeometryReader { g in
                let n = range.count
                Canvas { ctx, size in
                    let step = n > 1 ? size.width / CGFloat(n - 1) : 0
                    for i in 0..<n {
                        let x = CGFloat(i) * step
                        let v = range.lowerBound + i
                        let major = (v - range.lowerBound) % 4 == 0 || v == range.upperBound
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: size.height))
                        p.addLine(to: CGPoint(x: x, y: size.height - (v == value ? size.height : major ? size.height * 0.6 : size.height * 0.38)))
                        ctx.stroke(p, with: .color(v <= value ? Ink.amber : Ink.line),
                                   style: StrokeStyle(lineWidth: v == value ? 3 : 1.5, lineCap: .round))
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let f = min(max(d.location.x / max(g.size.width, 1), 0), 1)
                    let v = range.lowerBound + Int((f * CGFloat(n - 1)).rounded())
                    if v != value { value = v }
                })
            }
            .frame(height: 22)
            HStack {
                Text("\(range.lowerBound)"); Spacer(); Text("\(range.upperBound)")
            }
            .font(.mono(11, .regular, relativeTo: .caption2)).foregroundStyle(Ink.muted)
        }
        .padding(.vertical, 4)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(value)")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: value = min(value + 1, range.upperBound)
            case .decrement: value = max(value - 1, range.lowerBound)
            @unknown default: break
            }
        }
    }
}

/// Small dial for rows: the score or strength as lit ticks, the number in the middle.
struct MiniDial: View {
    let progress: Double
    var tone: Color = Ink.amber
    var label: String? = nil
    var size: CGFloat = 36
    var body: some View {
        ZStack {
            DialMark(progress: progress, lit: tone, index: nil, showsCenter: false, weight: 0.07)
            if let label {
                Text(label).font(.system(size: size * 0.3, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Ink.text).minimumScaleFactor(0.6)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}


/// "iPhone" or "iPad", for text that names the device Vault is running on.
enum Device {
    static let word: String = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
}
