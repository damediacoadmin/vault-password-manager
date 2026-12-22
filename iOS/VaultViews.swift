import SwiftUI

struct MainTabs: View {
    @ObservedObject var inbox = ExchangeInbox.shared
    @EnvironmentObject var store: VaultStore
    @State private var tab: Int = {
        #if DEBUG
        return DemoSeed.tab ?? 0
        #else
        return 0
        #endif
    }()

    var body: some View {
        tabs
            .onAppear { inbox.fetchIfNeeded() }
            .onChange(of: inbox.token) { _, _ in inbox.fetchIfNeeded() }
            .alert("Transfer did not finish", isPresented: Binding(get: { inbox.error != nil }, set: { if !$0 { inbox.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(inbox.error ?? "") }
            .sheet(item: $inbox.result) { r in
                NavigationStack { ImportReview(result: r) { inbox.result = nil } }
            }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            VaultHome(showHealth: { tab = 1 })
                .overlay(alignment: .bottom) { TrashUndoBar().animation(.easeOut(duration: 0.25), value: store.lastTrashed?.id) }
                .tabItem { Label("Vault", systemImage: "dial.medium") }.tag(0)
            HealthView().readableColumn()
                .tabItem { Label("Health", systemImage: "checkmark.shield.fill") }.tag(1)
            GeneratorView().readableColumn()
                .tabItem { Label("Generator", systemImage: "dice.fill") }.tag(2)
            SettingsView().readableColumn()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(3)
        }
    }
}

// MARK: - Shared pieces

extension View {
    /// Keeps a whole screen, title included, to a comfortable reading width on the wide inner screen.
    func readableColumn() -> some View {
        frame(maxWidth: 760).frame(maxWidth: .infinity).background(Ink.bg.ignoresSafeArea())
    }

    /// Dark grouped list on Vault's background.
    func inkList() -> some View {
        modifier(InkList())
    }
}

/// Grouped list on Vault's background, with room to scroll clear of the tab bar.
private struct InkList: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            // Room for the last rows to scroll clear of the floating tab bar.
            .contentMargins(.bottom, 88, for: .scrollContent)
            .background(Ink.bg.ignoresSafeArea())
    }
}

/// Letter tile for a login, or the item type's symbol for cards, IDs and notes. With Website Icons
/// turned on in Settings, a login shows its site's own icon once it has been fetched.
struct Monogram: View {
    let item: VaultItem
    var size: CGFloat = 36
    var attention = false
    @AppStorage(SiteIcons.settingKey) private var iconsOn = false
    @ObservedObject private var icons = SiteIcons.shared

    var body: some View {
        ZStack {
            // The site's own little dial: a ring of ticks, its index tick turned to a spot of its own.
            Circle().fill(Ink.row)
            if item.kind == .login {
                if iconsOn, let host = item.primaryHost, let img = icons.image(for: host) {
                    img.resizable().interpolation(.high).scaledToFill()
                        .frame(width: size * 0.62, height: size * 0.62)
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
                } else {
                    DialMark(progress: 0, unlit: Ink.line, index: Ink.amber.opacity(0.7), showsCenter: false, weight: 0.045,
                             indexReach: 0.9, indexAt: Monogram.dialSpot(item))
                    Text(Monogram.initials(item.displayName))
                        .font(.mono(size * 0.3, .medium))
                        .foregroundStyle(Ink.text)
                }
            } else {
                DialMark(progress: 0, unlit: Ink.line, index: Ink.muted, showsCenter: false, weight: 0.045, indexReach: 0.9)
                Image(systemName: item.kind.symbol)
                    .font(.system(size: size * 0.34, weight: .medium))
                    .foregroundStyle(Ink.mid)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: iconsOn ? item.primaryHost : nil) {
            if iconsOn, item.kind == .login, let host = item.primaryHost { await icons.load(host) }
        }
    }

    /// "GP" for Google Personal; "Gh" for GitHub and "Gm" for Gmail, so one-word names starting with
    /// the same letter still look different.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." || $0 == "_" })
            .filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        if words.count >= 2 { return words.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined() }
        guard let w = words.first ?? name.split(separator: " ").first, let first = w.first else { return "" }
        // A capital inside the word (GitHub, PayPal) is the better second letter; otherwise the next consonant.
        let rest = w.dropFirst()
        let second = rest.first(where: \.isUppercase)
            ?? rest.first(where: { $0.isLetter && !"aeiouAEIOU".contains($0) })
            ?? rest.first(where: { $0.isLetter || $0.isNumber })
        return String(first).uppercased() + (second.map { String($0).lowercased() } ?? "")
    }

    /// A stable spot on the dial from the site (or name), so tiles with the same letters still differ.
    static func dialSpot(_ item: VaultItem) -> Int {
        let key = (item.primaryHost.map(Domain.base) ?? item.displayName).lowercased()
        var h: UInt32 = 2166136261
        for b in key.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Int(h % 24)
    }
}

/// One login, card or note in a list.
struct ItemRow: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: VaultItem
    /// Pass when known (the home list precomputes it); otherwise worked out here.
    var needsAttention: Bool? = nil

    var body: some View {
        HStack(spacing: 12) {
            Monogram(item: item, attention: attention)
            VStack(alignment: .leading, spacing: 2) {
                // Large text: the name wraps to two lines and the FIX tag goes under it.
                let big = typeSize.isAccessibilitySize
                let layout = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    Text(item.displayName).font(.body.weight(.medium)).foregroundStyle(Ink.text).lineLimit(big ? 2 : 1)
                    if attention { Tag(text: "FIX", solid: false).accessibilityHidden(true) }
                }
                // The subdomain only helps when the name came from the web address; a name you chose says enough.
                let hint = item.title.isEmpty || item.title.contains(".") ? item.hostHint ?? "" : ""
                let line = [secondLine, hint].filter { !$0.isEmpty }.joined(separator: " · ")
                if !line.isEmpty {
                    // Long email addresses keep both ends ("dave.mil…@gmail.com"), which tells logins apart.
                    Text(line).font(.subheadline).foregroundStyle(Ink.mid).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            // Only favorites carry a star; adding one is a swipe, a long press or the star on the item itself.
            if item.favorite {
                Button { store.toggleFavorite(item.id) } label: {
                    Image(systemName: "star.fill").font(.body).foregroundStyle(Ink.amber)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(item.displayName) from Favorites")
            } else {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(attention ? String(localized: "Password needs attention") : "")
    }

    private var secondLine: String {
        switch item.kind {
        case .login: return item.username
        case .card, .bank: return item.subtitle.replacingOccurrences(of: "Ending in ", with: "•••• ")
        default: return item.subtitle.isEmpty ? item.kind.singular : item.subtitle
        }
    }

    private var attention: Bool {
        if let needsAttention { return needsAttention }
        guard item.kind == .login, !item.password.isEmpty else { return false }
        return PasswordGenerator.strength(item.password) == .weak
            || store.items.contains { $0.id != item.id && $0.kind == .login && $0.password == item.password }
    }
}
