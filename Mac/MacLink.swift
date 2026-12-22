import SwiftUI

/// Set up this Mac from Vault on the iPhone by scanning one QR code. Both screens then show the same
/// match number; the user clicks They Match here, and the Mac unlocks with the same master password
/// as the iPhone, plus Touch ID. "Other ways to link" keeps the typed sync code.
struct MacLinkView: View {
    @EnvironmentObject var store: VaultStore
    var sync: Sync?
    var done: () -> Void

    private enum Stage: Equatable { case qr, compare, waitingForPhone, saving, finished, failed(String) }
    @State private var stage: Stage = .qr
    @State private var requester: DeviceLink.Requester?
    @State private var number = ""
    @State private var from = ""
    @State private var stepText = ""
    @State private var error: String?
    @State private var typed = false
    @State private var other = false
    @State private var pollTask: Task<Void, Never>?
    @State private var refreshed = false

    init(sync: Sync?, done: @escaping () -> Void) { self.sync = sync; self.done = done }
    #if DEBUG
    /// Debug screenshots only: show a given request without polling.
    init(preview: DeviceLink.Requester, number: String? = nil) {
        sync = nil; done = {}; _requester = State(initialValue: preview)
        if let number { _stage = State(initialValue: .compare); _number = State(initialValue: number); _from = State(initialValue: "Test iPhone") }
    }
    #endif

    private var merging: Bool { store.state == .unlocked }

    var body: some View {
        Group {
            if typed {
                JoinVaultView(sync: sync) { wipe(); done() }
            } else {
                content.padding(28).frame(minWidth: 520, idealWidth: 520).background(Ink.bg)
            }
        }
        .onAppear { if requester == nil && !typed && stage == .qr { start() } }
        .onDisappear { wipe() }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Eyebrow("Link with iPhone"); Spacer() }
            switch stage {
            case .qr: qrStage
            case .compare: compareStage
            case .waitingForPhone:
                Text("Approve on your iPhone.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                Text("On \(from), tap They Match, Link with Face ID.").font(.plex(14)).foregroundStyle(Ink.mid)
                    .fixedSize(horizontal: false, vertical: true)
                Text(number).font(.mono(40, .medium)).tracking(4).foregroundStyle(Ink.amber).accessibilityLabel("Match number \(number)")
                waitingRow("Waiting for your iPhone")
                if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
                cancelRow
            case .saving:
                Text("Setting up this Mac.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                waitingRow(stepText.isEmpty ? "Downloading your vault" : stepText)
            case .finished:
                Text("This Mac is linked.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                Text(store.hasBiometrics
                     ? "This Mac unlocks with Touch ID or the same master password as your iPhone."
                     : "This Mac unlocks with the same master password as your iPhone.")
                    .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("linkFinished")
                HStack {
                    Spacer()
                    Button("Done") { done() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(minWidth: 120)
                        .keyboardShortcut(.defaultAction)
                }
            case .failed(let message):
                Text("Linking stopped.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                Text(message).font(.plex(14)).foregroundStyle(Ink.red).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { wipe(); done() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100)
                        .keyboardShortcut(.cancelAction)
                    Button("Start Again") { start() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(minWidth: 120)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func waitingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(LocalizedStringKey(text)).font(.plex(12)).foregroundStyle(Ink.muted)
        }
    }

    private var cancelRow: some View {
        HStack {
            Spacer()
            Button("Cancel") { wipe(); done() }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100)
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var qrStage: some View {
        Text("Scan this with your iPhone.").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
        Text("On your iPhone open Vault, Settings, Link a Mac or Browser, and point the camera at this code. Nothing to type.")
            .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
        if merging {
            Text("Anything already on this Mac is merged in.").font(.plex(13)).foregroundStyle(Ink.mid)
        }
        if !from.isEmpty {
            waitingRow("Connecting to \(from)").padding(.vertical, 6)
        } else if let r = requester {
            VStack(alignment: .leading, spacing: 10) {
                QRCodeImage(text: r.qr).frame(width: 260, height: 260).accessibilityLabel("Link QR code")
                Text(r.request.name).font(.plex(13, .medium)).foregroundStyle(Ink.text)
                waitingRow("Waiting for your iPhone")
            }
            .padding(.vertical, 6)
        }
        if refreshed { Text("New code. The old one expired after 9 minutes.").font(.plex(12)).foregroundStyle(Ink.muted) }
        if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
        DisclosureGroup(isExpanded: $other) {
            VStack(alignment: .leading, spacing: 6) {
                Text("No camera handy? Type the sync code from your iPhone and your recovery code instead.")
                    .font(.plex(12)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
                Button("Use a sync code instead") { wipe(); typed = true }.buttonStyle(.plain).font(.plex(13)).foregroundStyle(Ink.amber)
            }
            .padding(.top, 4)
        } label: {
            Text("Other ways to link").font(.plex(12)).foregroundStyle(Ink.muted)
        }
        cancelRow
    }

    @ViewBuilder private var compareStage: some View {
        Text("Linking from \(from)").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
        Text("Check that your iPhone shows the same number. Click They Match only if it does. Nothing is saved on this Mac until you do.")
            .font(.plex(14)).foregroundStyle(Ink.mid).fixedSize(horizontal: false, vertical: true)
        Text(number).font(.mono(40, .medium)).tracking(4).foregroundStyle(Ink.amber)
            .padding(.vertical, 8).accessibilityLabel("Match number \(number)").accessibilityIdentifier("matchNumber")
        if let error { Text(error).font(.plex(13)).foregroundStyle(Ink.red) }
        HStack {
            Spacer()
            Button("Cancel") { fail(.mismatch) }.buttonStyle(InkButtonStyle(kind: .secondary, height: 36)).frame(width: 100)
                .keyboardShortcut(.cancelAction)
            Button("They Match") { matched() }.buttonStyle(InkButtonStyle(kind: .primary, height: 36)).frame(minWidth: 120)
        }
        .padding(.top, 6)
    }

    // MARK: Steps

    private func start() {
        wipe()
        error = nil; stage = .qr; refreshed = false; number = ""; from = ""
        let r = DeviceLink.Requester(name: Host.current().localizedName ?? "Mac")
        requester = r
        LinkTrace.start("Mac showing a link code")
        pollTask = Task { @MainActor in await run(r) }
    }

    private func run(_ r: DeviceLink.Requester) async {
        var answeredAt: Date?
        while !Task.isCancelled, requester === r {
            // An iPhone said hello but never finished: show a fresh code rather than wait forever.
            if let t = answeredAt, r.number == nil, Date().timeIntervalSince(t) > 75 {
                LinkTrace.add("iPhone stopped answering; new code"); start(); error = String(localized: "Your iPhone stopped before finishing. Scan this new code."); return
            }
            // Swap in a fresh code shortly before this one expires, while no iPhone has answered.
            if !r.answered, Date().timeIntervalSince(r.started) > DeviceLink.lifetime - 20 { start(); refreshed = true; return }
            do {
                switch try await r.poll() {
                case .waiting:
                    if r.answered, answeredAt == nil {
                        answeredAt = Date(); LinkTrace.add("iPhone said hello: \(r.senderName ?? "")"); from = r.senderName ?? "iPhone"
                    }
                case .compare(let n, let name):
                    if stage != .compare { LinkTrace.add("Showing match number"); number = n; from = name; stage = .compare }
                case .waitingForPhone:
                    stage = .waitingForPhone
                case .ready(let a):
                    LinkTrace.add("Vault received from \(a.from)")
                    stage = .saving
                    await save(a)
                    return
                }
                error = nil
            } catch let e as DeviceLink.LinkError where DeviceLink.isTransient(e) {
                error = e.localizedDescription   // keep trying
            } catch let e as DeviceLink.LinkError {
                LinkTrace.add("Stopped: \(e.localizedDescription)"); fail(e); return
            } catch {
                fail(.bad); return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func matched() {
        guard let r = requester else { return }
        LinkTrace.add("Numbers match, clicked on the Mac")
        r.match()
        stage = .waitingForPhone
    }

    private func save(_ a: DeviceLink.Accepted) async {
        do {
            try await Sync.join(linked: a, store: store, useBiometrics: VaultCrypto.biometryAvailable) { stepText = $0 }
            LinkTrace.add("Saved, sync on")
            sync?.setEnabled(true)
            wipe()
            stage = .finished
        } catch {
            LinkTrace.add("Save failed: \(error.localizedDescription)")
            wipe()
            stage = .failed(error.localizedDescription)
        }
    }

    private func fail(_ e: DeviceLink.LinkError) {
        wipe()
        stage = .failed(e.localizedDescription)
    }

    /// Drops every piece of link material held by this screen.
    private func wipe() {
        pollTask?.cancel(); pollTask = nil
        requester?.cancel(); requester = nil
    }
}
