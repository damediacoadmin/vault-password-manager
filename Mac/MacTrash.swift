import SwiftUI

/// Mac Trash: restore items or delete them for good. Each is deleted automatically 30 days after it was moved here.
struct MacTrash: View {
    @EnvironmentObject var store: VaultStore
    @State private var confirmEmpty = false
    @State private var deleting: VaultItem?

    var body: some View {
        let items = store.trashedItems
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Trash").font(.plex(24, .semibold)).foregroundStyle(Ink.text)
                    Spacer()
                    if !items.isEmpty { CapsButton("Empty Trash", color: Ink.red) { confirmEmpty = true } }
                }
                Text("Items are deleted for good 30 days after you move them here.").font(.plex(13)).foregroundStyle(Ink.mid).padding(.top, 6).padding(.bottom, 16)
                Hairline()
                ForEach(items) { it in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.displayName).font(.plex(14, .medium)).foregroundStyle(Ink.text)
                            Text("\(it.kind.singular) · \(MacTrash.daysLeft(it))").font(.plex(12)).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        CapsButton("Restore") { store.restore(it.id) }
                        CapsButton("Delete now", color: Ink.red) { deleting = it }
                    }
                    .frame(minHeight: 52)
                    Hairline()
                }
                if items.isEmpty { Text("Trash is empty.").font(.plex(13)).foregroundStyle(Ink.muted).padding(.top, 16) }
            }
            .padding(32)
        }
        .frame(maxWidth: .infinity)
        .confirmationDialog(String(AttributedString(localized: "Delete ^[\(items.count) item](inflect: true) for good?").characters), isPresented: $confirmEmpty) {
            Button("Empty Trash", role: .destructive) { store.emptyTrash() }
        } message: { Text("This cannot be undone.") }
        .confirmationDialog("Delete \(deleting?.displayName ?? "this item") for good?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Now", role: .destructive) { if let d = deleting { store.deleteNow(d.id) }; deleting = nil }
        } message: { Text("This cannot be undone.") }
    }

    static func daysLeft(_ it: VaultItem) -> String {
        guard let t = it.trashed else { return "" }
        let left = max(0, Int(ceil(t.addingTimeInterval(VaultItem.trashDays * 86_400).timeIntervalSinceNow / 86_400)))
        return left <= 1 ? "deleted tomorrow" : "deleted in \(left) days"
    }
}

/// "Moved to Trash" with Undo, for a few seconds after a delete.
struct MacUndoBar: View {
    @EnvironmentObject var store: VaultStore
    var body: some View {
        if let it = store.lastTrashed {
            HStack {
                Text("\(it.displayName) moved to Trash").font(.plex(13)).foregroundStyle(Ink.text).lineLimit(1)
                Spacer()
                CapsButton("Undo") { store.restore(it.id) }.keyboardShortcut("z", modifiers: .command)
            }
            .padding(.leading, 16).padding(.trailing, 6).frame(height: 44)
            .background(Ink.panelHi, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Ink.control))
            .padding(16)
            .task(id: it.id) {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if store.lastTrashed?.id == it.id { store.lastTrashed = nil }
            }
        }
    }
}
