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
                    Circle().fill(configuration.isOn ? Ink.text : Ink.mid)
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
        if typeSize.isAccessibilitySize {
            ScrollView(.horizontal, showsIndicators: false) { row(fill: false) }
                .scrollClipDisabled()
        } else {
            row(fill: true)
        }
    }

    private func row(fill: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { withAnimation(.snappy(duration: 0.22)) { selection = o } } label: {
                    Text(title(o))
                        .font(.subheadline.weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? Ink.amber : Ink.mid)
                        .lineLimit(1).minimumScaleFactor(fill ? 0.8 : 1)
                        .fixedSize(horizontal: !fill, vertical: false)
                        .padding(.horizontal, fill ? 0 : 14)
                        .frame(maxWidth: fill ? .infinity : nil, minHeight: 36)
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
        .padding(.vertical, 3).padding(.horizontal, 4)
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
                Text(label).foregroundStyle(Ink.text)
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

