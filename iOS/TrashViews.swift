import SwiftUI

/// "Moved to Trash" with Undo, shown for a few seconds after a delete.
struct TrashUndoBar: View {
    @EnvironmentObject var store: VaultStore

    var body: some View {
        if let it = store.lastTrashed {
            HStack(spacing: 12) {
                Image(systemName: "trash").foregroundStyle(Ink.mid).accessibilityHidden(true)
                Text("\(it.displayName) moved to Trash").font(.subheadline).foregroundStyle(Ink.text).lineLimit(2)
                Spacer(minLength: 8)
                Button("Undo") { store.restore(it.id) }.fontWeight(.semibold).foregroundStyle(Ink.amber)
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            .background(Ink.panelHi, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Ink.control))
            .padding(.horizontal, 16).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: it.id) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if store.lastTrashed?.id == it.id { withAnimation { store.lastTrashed = nil } }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Items moved to the Trash: restore them or delete them for good. Each is deleted automatically
/// 30 days after it was moved here.
struct TrashView: View {
    @EnvironmentObject var store: VaultStore
    @State private var confirmEmpty = false
    @State private var deleting: VaultItem?

    var body: some View {
        let items = store.trashedItems
        List {
            if !items.isEmpty {
                Section {
                    ForEach(items) { it in
                        HStack(spacing: 12) {
                            Monogram(item: it)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(it.displayName).font(.body.weight(.medium)).foregroundStyle(Ink.text).lineLimit(2)
                                Text(Self.daysLeft(it)).font(.subheadline).foregroundStyle(Ink.mid)
                            }
                            Spacer(minLength: 4)
                            Button("Restore") { store.restore(it.id) }.buttonStyle(.borderless).foregroundStyle(Ink.amber)
                        }
                        .listRowBackground(Ink.row)
                        .swipeActions(edge: .trailing) {
                            Button("Delete Now", role: .destructive) { deleting = it }
                        }
                        .swipeActions(edge: .leading) {
                            Button("Restore") { store.restore(it.id) }.tint(Ink.amber)
                        }
                        .contextMenu {
                            Button { store.restore(it.id) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                            Button(role: .destructive) { deleting = it } label: { Label("Delete Now", systemImage: "trash") }
                        }
                    }
                } footer: {
                    Text("Items are deleted for good 30 days after you move them here.")
                }
            }
        }
        .inkList()
        .overlay {
            if items.isEmpty { ContentUnavailableView("Trash is empty", systemImage: "trash") }
        }
        .navigationTitle("Trash")
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .primaryAction) { Button("Empty", role: .destructive) { confirmEmpty = true } }
            }
        }
        .confirmationDialog(String(AttributedString(localized: "Delete ^[\(items.count) item](inflect: true) for good? This cannot be undone.").characters),
                            isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) { store.emptyTrash() }
        }
        .confirmationDialog("Delete \(deleting?.displayName ?? "this item") for good? This cannot be undone.",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete Now", role: .destructive) { if let d = deleting { store.deleteNow(d.id) }; deleting = nil }
        }
    }

    static func daysLeft(_ it: VaultItem) -> String {
        guard let t = it.trashed else { return "" }
        let left = max(0, Int(ceil((t.addingTimeInterval(VaultItem.trashDays * 86_400).timeIntervalSinceNow) / 86_400)))
        return left <= 1 ? String(localized: "Deleted tomorrow") : String(localized: "Deleted in \(left) days")
    }
}
