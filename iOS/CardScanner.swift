import SwiftUI
import VisionKit

/// Camera scanner for payment cards (text on the front) and driver's licenses (barcode on the back).
/// Uses Apple's on-device text and barcode recognition. Nothing is recorded, saved or sent.
struct CardScannerView: View {
    enum Mode { case card, license }
    let mode: Mode
    var onCard: (CardScan.Result) -> Void = { _ in }
    var onLicense: (LicenseScan.Result) -> Void = { _ in }
    var onCancel: () -> Void

    @State private var found: CardScan.Result?
    @State private var hint: String?
    @State private var lastNumber = ""

    var body: some View {
        ZStack {
            Ink.bg.ignoresSafeArea()
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                LiveScanner(mode: mode, onLines: handle(lines:), onBarcode: handle(barcode:)).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 14).stroke(found == nil ? Ink.amber : Color.green, lineWidth: 2)
                    .aspectRatio(mode == .card ? 1.586 : 3.2, contentMode: .fit).padding(.horizontal, 28)
            } else {
                VStack(spacing: 12) {
                    Text("Scanning isn't available here.").font(.plex(17, .medium)).foregroundStyle(Ink.text)
                    Text(DataScannerViewController.isSupported
                         ? "Turn on camera access for Vault in Settings, then try again."
                         : "This device can't read text with the camera. Type the details in instead.")
                        .font(.plex(15)).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                }
                .padding(24)
            }
            VStack {
                HStack {
                    Eyebrow(mode == .card ? String(localized: "Scan card") : String(localized: "Scan driver's license"), color: Ink.text)
                    Spacer()
                    CapsButton("Cancel", color: Ink.text, action: onCancel)
                }
                .padding(.horizontal, 16)
                Spacer()
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                Text(hint ?? (mode == .card
                              ? "Hold the front of the card inside the frame. Vault reads the number, expiry and name."
                              : "Turn the license over and hold the barcode on the back inside the frame."))
                    .font(.plex(14)).foregroundStyle(Ink.text).multilineTextAlignment(.center)
                    .padding(16).background(Ink.bg.opacity(0.85), in: RoundedRectangle(cornerRadius: 6)).padding(16)
                }
            }
        }
    }

    /// Waits a moment after the number is found so the expiry and name can be read too.
    private func handle(lines: [String]) {
        guard mode == .card, let r = CardScan.parse(lines) else { return }
        // Only trust a number read the same way twice, so one bad frame can't slip in.
        guard r.number == lastNumber else { lastNumber = r.number; return }
        let first = found == nil
        if let f = found, f.expires != nil, f.name != nil { return }
        found = r
        hint = String(localized: "Got the \(r.brand) number ending in \(r.last4). Hold still…")
        if r.expires != nil && r.name != nil { finish() }
        else if first { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { finish() } }
    }

    private func handle(barcode: String) {
        guard mode == .license, let r = LicenseScan.parse(barcode) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onLicense(r)
    }

    @State private var done = false
    private func finish() {
        guard !done, let f = found else { return }
        done = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCard(f)
    }
}

private struct LiveScanner: UIViewControllerRepresentable {
    let mode: CardScannerView.Mode
    var onLines: ([String]) -> Void
    var onBarcode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let types: Set<DataScannerViewController.RecognizedDataType> = mode == .card
            ? [.text()] : [.barcode(symbologies: [.pdf417])]
        let vc = DataScannerViewController(recognizedDataTypes: types, qualityLevel: .accurate, recognizesMultipleItems: true,
                                           isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true,
                                           isGuidanceEnabled: false, isHighlightingEnabled: false)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) { vc.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: LiveScanner
        private var seen: [String] = []
        init(_ p: LiveScanner) { parent = p }

        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) { update(allItems) }
        func dataScanner(_ s: DataScannerViewController, didUpdate items: [RecognizedItem], allItems: [RecognizedItem]) { update(allItems) }

        private func update(_ items: [RecognizedItem]) {
            for item in items {
                switch item {
                case .text(let t):
                    for line in t.transcript.split(whereSeparator: \.isNewline).map(String.init) where !seen.contains(line) {
                        seen.append(line)
                    }
                case .barcode(let b):
                    if let p = b.payloadStringValue { parent.onBarcode(p) }
                @unknown default: break
                }
            }
            if seen.count > 200 { seen.removeFirst(seen.count - 200) }
            parent.onLines(seen)
        }
    }
}
