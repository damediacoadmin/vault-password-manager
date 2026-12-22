import SwiftUI
import AVFoundation

/// Camera view that reads a QR code and hands back the text. Frames never leave the device and
/// nothing is saved. Each step (camera access, which camera, codes seen) goes to LinkTrace without
/// the code's contents, so a failed scan can be explained from Settings.
struct QRScannerView: View {
    var title = "Scan 2FA QR code"
    var hint = String(localized: "On the site's security page, turn two-factor on and point the camera at its QR code.")
    var accept: (String) -> Bool = { $0.lowercased().hasPrefix("otpauth://") && TOTP($0) != nil }
    /// What to say when the camera sees a QR code this screen does not take. Nil gives a general note.
    var explain: (String) -> String? = { _ in nil }
    /// Optional way around the camera, shown under it (for example typing a code instead).
    var alternative: (label: String, action: () -> Void)? = nil
    var onResult: (String?) -> Void
    @State private var access: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var notice: String?
    @State private var noticeID = 0
    @State private var torch = false
    @State private var hasTorch = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Ink.bg.ignoresSafeArea()
            switch access {
            case .authorized:
                CameraPreview(accept: accept, torch: torch, found: { onResult($0) }, rejected: { s in
                    notice = explain(s) ?? "That QR code is not one this screen can use. Check that you are scanning the right code."
                    noticeID += 1
                    let id = noticeID
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if noticeID == id { notice = nil } }
                }, torchAvailable: { hasTorch = $0 }).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 6).stroke(Ink.amber, lineWidth: 2).frame(width: 260, height: 260)
                    .accessibilityHidden(true)
            case .notDetermined:
                ProgressView().tint(Ink.text)
            default:
                VStack(spacing: 14) {
                    Text("Vault can't use the camera.").font(.plex(17, .medium)).foregroundStyle(Ink.text)
                    Text(access == .restricted ? "The camera is restricted on this \(Device.word), for example by Screen Time."
                                               : "Turn on Camera for Vault in Settings to scan QR codes.")
                        .font(.plex(15)).foregroundStyle(Ink.mid).multilineTextAlignment(.center)
                    if access == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") { openURL(url) }.buttonStyle(InkButtonStyle(kind: .accentOutline))
                    }
                }
                .padding(24)
            }
            VStack {
                HStack {
                    Eyebrow(title, color: Ink.text)
                    Spacer()
                    if hasTorch && access == .authorized {
                        Button { torch.toggle() } label: {
                            Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill").foregroundStyle(Ink.text)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(torch ? String(localized: "Turn light off") : String(localized: "Turn light on"))
                    }
                    CapsButton("Cancel", color: Ink.text) { LinkTrace.add("Scanner closed"); onResult(nil) }
                }
                .padding(.horizontal, 16)
                Spacer()
                VStack(spacing: 10) {
                    Text(notice ?? hint)
                        .font(.plex(14)).foregroundStyle(notice == nil ? Ink.text : Ink.amber).multilineTextAlignment(.center)
                    if let alternative {
                        Button(alternative.label, action: alternative.action)
                            .buttonStyle(InkButtonStyle(kind: .accentOutline, height: 44))
                    }
                }
                .padding(16).background(Ink.bg.opacity(0.85), in: RoundedRectangle(cornerRadius: 6)).padding(16)
            }
        }
        .task {
            #if DEBUG
            // UI tests: the simulator has no camera, so `-scan TEXT` feeds TEXT through the same checks a
            // camera read gets. Debug builds only.
            if let s = DemoSeed.value("-scan") {
                try? await Task.sleep(for: .seconds(1.5))
                if accept(s) { LinkTrace.add("Read \(LinkTrace.kind(of: s)) (test)"); onResult(s) }
                else { notice = explain(s) ?? "That QR code is not one this screen can use. Check that you are scanning the right code." }
                return
            }
            #endif
            LinkTrace.add("Scanner opened, camera access \(Self.describe(access))")
            if access == .notDetermined {
                let ok = await AVCaptureDevice.requestAccess(for: .video)
                access = AVCaptureDevice.authorizationStatus(for: .video)
                LinkTrace.add("Camera access asked: \(ok ? "allowed" : "not allowed")")
            }
        }
    }

    static func describe(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "allowed"
        case .denied: return "denied in Settings"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }
}

private struct CameraPreview: UIViewControllerRepresentable {
    var accept: (String) -> Bool
    var torch: Bool
    var found: (String) -> Void
    var rejected: (String) -> Void
    var torchAvailable: (Bool) -> Void
    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController(); c.accept = accept; c.found = found; c.rejected = rejected; c.torchAvailable = torchAvailable; return c
    }
    func updateUIViewController(_ vc: ScannerController, context: Context) { vc.setTorch(torch) }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var found: (String) -> Void = { _ in }
    var accept: (String) -> Bool = { _ in true }
    var rejected: (String) -> Void = { _ in }
    var torchAvailable: (Bool) -> Void = { _ in }
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "vault.scanner")
    private var device: AVCaptureDevice?
    private var preview: AVCaptureVideoPreviewLayer?
    private var done = false
    private var lastRejected: String?
    private var sawAny = false

    /// Prefers a multi-camera device so iOS can switch to the lens that focuses close up.
    static func bestCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
                                         mediaType: .video, position: .back).devices.first
            ?? AVCaptureDevice.default(for: .video)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = Self.bestCamera() else { LinkTrace.add("No camera found"); return }
        self.device = device
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            LinkTrace.add("Camera could not start: \(error.localizedDescription)"); return
        }
        session.beginConfiguration()
        guard session.canAddInput(input) else { session.commitConfiguration(); LinkTrace.add("Camera input refused"); return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { session.commitConfiguration(); LinkTrace.add("Code reader refused"); return }
        session.addOutput(output)
        session.commitConfiguration()
        // Types can be set only after the output joins the session.
        guard output.availableMetadataObjectTypes.contains(.qr) else { LinkTrace.add("This camera cannot read QR codes"); return }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(self, queue: .main)
        configureFocus(device)
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        torchAvailable(device.hasTorch)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapToFocus(_:))))
        LinkTrace.add("Camera: \(device.localizedName), zoom \(String(format: "%.1f", device.videoZoomFactor))")
        queue.async { [session] in
            session.startRunning()
            let running = session.isRunning
            DispatchQueue.main.async { LinkTrace.add(running ? String(localized: "Camera running") : String(localized: "Camera did not start")) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.done, !self.sawAny else { return }
            LinkTrace.add("No QR code seen in 15 seconds")
        }
    }

    /// Continuous autofocus aimed near, and a starting zoom so a code fills the frame from farther away.
    private func configureFocus(_ d: AVCaptureDevice) {
        do {
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isAutoFocusRangeRestrictionSupported { d.autoFocusRangeRestriction = .near }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            if d.isVirtualDevice, let first = d.virtualDeviceSwitchOverVideoZoomFactors.first {
                // On a multi-camera device, zoom 1 is the ultra wide. Start at the main lens; iOS switches
                // to the ultra wide on its own when the code is too close for the main lens to focus.
                d.videoZoomFactor = min(CGFloat(truncating: first), d.activeFormat.videoMaxZoomFactor)
            } else {
                // Apple's guidance for small codes: zoom so a 40 mm code at the closest focus distance fills
                // most of the frame.
                let minFocus = Float(d.minimumFocusDistance)   // millimetres, -1 if unknown
                if minFocus > 0 {
                    let half = d.activeFormat.videoFieldOfView / 2 * .pi / 180
                    let needed = (40 / 0.8) / tan(half)
                    if needed < minFocus {
                        d.videoZoomFactor = min(CGFloat(minFocus / needed), d.activeFormat.videoMaxZoomFactor, 4)
                    }
                }
            }
        } catch { LinkTrace.add("Focus setup failed: \(error.localizedDescription)") }
    }

    @objc private func tapToFocus(_ g: UITapGestureRecognizer) {
        guard let d = device, let preview, d.isFocusPointOfInterestSupported else { return }
        let p = preview.captureDevicePointConverted(fromLayerPoint: g.location(in: view))
        try? d.lockForConfiguration()
        d.focusPointOfInterest = p
        if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
        d.unlockForConfiguration()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let d = self?.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            d.unlockForConfiguration()
        }
    }

    func setTorch(_ on: Bool) {
        guard let d = device, d.hasTorch, d.torchMode != (on ? .on : .off), (try? d.lockForConfiguration()) != nil else { return }
        d.torchMode = on ? .on : .off
        d.unlockForConfiguration()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(false)
        queue.async { [session] in session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done, let s = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        sawAny = true
        guard accept(s) else {
            // Say so once per code instead of ignoring it, so a wrong code is not mistaken for a broken camera.
            if s != lastRejected { lastRejected = s; LinkTrace.add("Saw \(LinkTrace.kind(of: s)), not taken here"); rejected(s) }
            return
        }
        done = true
        LinkTrace.add("Read \(LinkTrace.kind(of: s))")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        setTorch(false)
        queue.async { [session] in session.stopRunning() }
        found(s)
    }
}
