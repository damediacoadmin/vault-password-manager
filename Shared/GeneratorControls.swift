import SwiftUI

/// Length and character choices for a new password. Changes are remembered for next time.
struct GeneratorControls: View {
    @Binding var options: PasswordGenerator.Options

    var body: some View {
        #if os(iOS)
        VStack(spacing: 4) {
            Picker("Style", selection: $options.style) {
                ForEach(PasswordGenerator.Options.Style.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.vertical, 4)
            if options.style == .characters {
                Stepper(value: $options.length, in: 8...64) { label("Length", options.length) }
                toggle("Special characters  ! # $ %", $options.symbols)
                toggle("Numbers", $options.digits)
            } else {
                Stepper(value: $options.wordCount, in: 3...10) { label("Words", options.wordCount) }
                toggle("Special characters  ! # $ %", $options.symbols)
                toggle("Capital letters", $options.capitals)
                toggle("Add a number", $options.number)
            }
        }
        .onChange(of: options) { _, o in PasswordGenerator.saved = o }
        #else
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(PasswordGenerator.Options.Style.allCases, id: \.self) { s in
                    Button { options.style = s } label: {
                        Text(LocalizedStringKey(s.rawValue)).font(.plex(14, .medium)).foregroundStyle(options.style == s ? Ink.text : Ink.mid)
                            .frame(maxWidth: .infinity).frame(height: 40).background(options.style == s ? Ink.panelHi : .clear)
                    }
                    .buttonStyle(.plain)
                    if s == .words { Rectangle().fill(Ink.line).frame(width: 1) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6)).controlBorder(6)
            .padding(.bottom, 6)
            if options.style == .characters {
                stepper("Length", $options.length, 8...64)
                toggle("Special characters  ! # $ %", $options.symbols)
                toggle("Numbers", $options.digits)
            } else {
                stepper("Words", $options.wordCount, 3...10)
                toggle("Special characters  ! # $ %", $options.symbols)
                toggle("Capital letters", $options.capitals)
                toggle("Add a number", $options.number)
            }
        }
        .onChange(of: options) { _, o in PasswordGenerator.saved = o }
        #endif
    }

    private func label(_ title: String, _ n: Int) -> some View {
        HStack { Text(LocalizedStringKey(title)).foregroundStyle(Ink.text); Spacer(); Text("\(n)").monospacedDigit().foregroundStyle(Ink.mid) }
    }

    private func stepper(_ label: String, _ v: Binding<Int>, _ r: ClosedRange<Int>) -> some View {
        HStack(spacing: 0) {
            Text(LocalizedStringKey(label)).font(.plex(15)).foregroundStyle(Ink.text)
            Spacer()
            Button { if v.wrappedValue > r.lowerBound { v.wrappedValue -= 1 } } label: { Text("−").font(.mono(20)).frame(width: 44, height: 44) }
                .accessibilityLabel("Less")
            Text("\(v.wrappedValue)").font(.mono(16, .medium)).frame(minWidth: 28)
            Button { if v.wrappedValue < r.upperBound { v.wrappedValue += 1 } } label: { Text("+").font(.mono(20)).frame(width: 44, height: 44) }
                .accessibilityLabel("More")
        }
        .foregroundStyle(Ink.text).buttonStyle(.plain)
    }

    private func toggle(_ label: String, _ v: Binding<Bool>) -> some View {
        InkToggle(isOn: v, label: label).frame(minHeight: 44)
    }
}
