import SwiftUI

// MARK: - Edit

/// Form row with a small label over the field.
/// A field you name yourself: its name, its value, and whether the value is hidden.
struct CustomFieldRow: View {
    @Binding var field: VaultItem.Field
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $field.label, prompt: Text("Field name").foregroundStyle(Ink.muted)).accessibilityLabel("Field name")
                .font(.footnote.weight(.medium)).foregroundStyle(Ink.mid)
                .accessibilityLabel("Field name")
            HStack(spacing: 4) {
                Group {
                    if field.secret && !shown {
                        SecureField("", text: $field.value, prompt: Text("Value").foregroundStyle(Ink.muted)).accessibilityLabel(field.label.isEmpty ? "Value" : field.label)
                    } else {
                        TextField("", text: $field.value, prompt: Text("Value").foregroundStyle(Ink.muted), axis: .vertical).accessibilityLabel(field.label.isEmpty ? "Value" : field.label)
                    }
                }
                .font(field.secret ? .mono(17, relativeTo: .body) : .body).foregroundStyle(Ink.text)
                .textInputAutocapitalization(field.secret ? .never : .sentences).autocorrectionDisabled(field.secret)
                .accessibilityLabel(field.label.isEmpty ? "Value" : field.label)
                if field.secret {
                    Button { shown.toggle() } label: { Image(systemName: shown ? "eye.slash" : "eye").frame(width: 44, height: 44) }
                        .buttonStyle(.borderless).foregroundStyle(Ink.mid)
                        .accessibilityLabel(shown ? String(localized: "Hide value") : String(localized: "Show value"))
                }
            }
            Toggle("Hidden", isOn: $field.secret).font(.subheadline).foregroundStyle(Ink.mid)
        }
        .padding(.vertical, 2)
    }
}

struct LabeledField<Field: View>: View {
    let label: String
    @ViewBuilder var field: Field
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(label)).font(.footnote).foregroundStyle(Ink.muted)
            field.foregroundStyle(Ink.text)
        }
        .padding(.vertical, 2)
    }
}

struct ItemEditView: View {
    @EnvironmentObject var store: VaultStore
    @Environment(\.dismiss) var dismiss
    @State var item: VaultItem
    let isNew: Bool
    @State private var newPassword = ""
    @State private var websites: [EditableURL] = []
    @State private var apps: [String] = []
    @State private var confirmDelete = false
    @State private var scanning = false
    @State private var scanningCard = false
    @State private var scanningLicense = false
    @State private var genOptions = PasswordGenerator.saved
    @State private var showGen = false
    @State private var confirmDiscard = false
    private let original: VaultItem

    init(item: VaultItem, isNew: Bool) {
        var it = item
        let wantsScan = it.otp == "scan"
        if wantsScan { it.otp = "" }
        _item = State(initialValue: it)
        original = it
        self.isNew = isNew
        _newPassword = State(initialValue: it.password)
        _websites = State(initialValue: EditableURL.rows(for: it))
        _apps = State(initialValue: it.appURLs)
        _scanning = State(initialValue: wantsScan)
    }

    var body: some View {
        Form {
            Section {
                LabeledField(label: "Title") {
                    TextField("", text: $item.title, prompt: Text(item.kind == .login ? "Site or app name" : item.kind.singular).foregroundStyle(Ink.muted)).accessibilityLabel("Title")
                }
                .listRowBackground(Ink.row)
                if item.kind == .login {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledField(label: "Username or email") {
                            TextField("", text: $item.username).accessibilityLabel("Username or email")
                                .textContentType(.username).keyboardType(.emailAddress)
                        }
                        UsernameChips(username: $item.username, inset: 0)
                    }
                    .listRowBackground(Ink.row)
                    HStack(alignment: .bottom) {
                        LabeledField(label: "Password") {
                            TextField("", text: $newPassword, axis: .vertical).font(.mono(17, relativeTo: .body)).accessibilityLabel("Password")
                        }
                        Button { newPassword = PasswordGenerator.make(genOptions); withAnimation { showGen = true } } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.amber)
                        .accessibilityLabel("Generate a new password")
                    }
                    .listRowBackground(Ink.row)
                    if showGen {
                        GeneratorControls(options: $genOptions)
                            .onChange(of: genOptions) { _, o in newPassword = PasswordGenerator.make(o) }
                            .listRowBackground(Ink.row)
                    }
                    ForEach($websites) { $site in
                        HStack(alignment: .bottom) {
                            LabeledField(label: site.id == websites.first?.id ? "Website" : String(localized: "Other website")) {
                                TextField("", text: $site.text, prompt: Text("example.com").foregroundStyle(Ink.muted)).accessibilityLabel(site.id == websites.first?.id ? "Website" : String(localized: "Other website"))
                                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            if websites.count > 1 {
                                Button { websites.removeAll { $0.id == site.id } } label: {
                                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.borderless).foregroundStyle(Ink.muted)
                                .accessibilityLabel("Remove website \(site.text)")
                            }
                        }
                        .listRowBackground(Ink.row)
                    }
                    Button { websites.append(EditableURL(text: "")) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus").accessibilityHidden(true)
                            Text("Add another website").fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .foregroundStyle(Ink.amber)
                    .listRowBackground(Ink.row)
                    ForEach(apps, id: \.self) { app in
                        HStack(alignment: .bottom) {
                            LabeledField(label: "App") { Text(app.dropFirst(4)).font(.mono(15, relativeTo: .body)) }
                            Spacer(minLength: 0)
                            Button { apps.removeAll { $0 == app } } label: {
                                Image(systemName: "minus.circle").frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless).foregroundStyle(Ink.muted)
                            .accessibilityLabel("Remove app link \(app.dropFirst(4))")
                        }
                        .listRowBackground(Ink.row)
                    }
                }
            }
            if item.kind == .login {
                Section {
                    HStack(alignment: .bottom) {
                        LabeledField(label: "2FA setup key") {
                            TextField("", text: $item.otp, prompt: Text("Optional").foregroundStyle(Ink.muted)).font(.mono(17, relativeTo: .body)).accessibilityLabel("2FA setup key")
                        }
                        Button { scanning = true } label: {
                            Image(systemName: "qrcode.viewfinder").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless).foregroundStyle(Ink.amber)
                        .accessibilityLabel("Scan 2FA QR code")
                    }
                    .listRowBackground(Ink.row)
                } footer: {
                    Text("Scan the QR code a site shows when you turn on two-factor sign-in, and Vault makes the codes.")
                }
            }
            if item.kind == .card || item.kind == .identity {
                Section {
                    Button { if item.kind == .card { scanningCard = true } else { scanningLicense = true } } label: {
                        Label(item.kind == .card ? String(localized: "Scan Card with Camera") : String(localized: "Scan Driver's License"),
                              systemImage: item.kind == .card ? "creditcard.viewfinder" : "barcode.viewfinder")
                    }
                    .foregroundStyle(Ink.amber)
                    .listRowBackground(Ink.row)
                }
            }
            Section {
                let builtIn = item.kind.builtInLabels
                ForEach($item.fields) { $f in
                    Group {
                        if builtIn.contains(f.label) {
                            LabeledField(label: f.displayLabel) {
                                TextField("", text: $f.value).font(f.secret ? .mono(17, relativeTo: .body) : .body).accessibilityLabel(f.displayLabel)
                            }
                            .onChange(of: f.value) { _, v in
                                let n = FieldFormat.apply(v, label: f.label, kind: item.kind,
                                                          idType: item.fields.first(where: { $0.label == "Type" })?.value ?? "")
                                if n != v { f.value = n }
                            }
                        } else {
                            CustomFieldRow(field: $f)
                        }
                    }
                    .listRowBackground(Ink.row)
                }
                .onDelete { item.fields.remove(atOffsets: $0) }
                Button { item.fields.append(.init(label: "", value: "")) } label: {
                    Label("Add Field", systemImage: "plus.circle.fill")
                }
                .foregroundStyle(Ink.amber)
                .listRowBackground(Ink.row)
            } header: {
                if item.kind == .login || item.kind == .note { Text("Custom fields") }
            } footer: {
                if item.fields.contains(where: { !builtIn(item).contains($0.label) }) {
                    Text("Name each field. Turn on Hidden for anything private: it stays covered until you tap Show, and copies clear after 60 seconds.")
                }
            }
            .onAppear { if item.fields.isEmpty { item.fields = item.kind.defaultFields } }
            Section {
                LabeledField(label: "Notes") {
                    TextField("", text: $item.notes, axis: .vertical).lineLimit(3...12).accessibilityLabel("Notes")
                }
                .listRowBackground(Ink.row)
                LabeledField(label: "Collection") {
                    TextField("", text: $item.collection, prompt: Text("Optional, like Work").foregroundStyle(Ink.muted)).accessibilityLabel("Collection")
                }
                .listRowBackground(Ink.row)
                LabeledField(label: "Tags") {
                    TextField("", text: Binding(get: { (item.tags ?? []).joined(separator: ", ") },
                                                set: { item.tags = VaultItem.tags(from: $0) }),
                              prompt: Text("Optional, like travel, family").foregroundStyle(Ink.muted))
                        .textInputAutocapitalization(.never).accessibilityLabel("Tags")
                }
                .listRowBackground(Ink.row)
            }
            if !isNew {
                Section {
                    Button("Move to Trash", role: .destructive) { confirmDelete = true }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Ink.row)
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .inkList()
        .dismissesKeyboard()
        .navigationTitle(isNew ? "New \(item.kind.singular)" : "Edit \(item.kind.singular)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { SaveButton(action: save).disabled(!draft.hasContent) }
        }
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("Move this item to the Trash? You can restore it for 30 days.", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { store.delete(item.id); dismiss() }
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $scanningCard) {
            CardScannerView(mode: .card, onCard: { r in scanningCard = false; apply(r) }, onCancel: { scanningCard = false })
        }
        .fullScreenCover(isPresented: $scanningLicense) {
            CardScannerView(mode: .license, onLicense: { r in scanningLicense = false; apply(r) }, onCancel: { scanningLicense = false })
        }
        .sheet(isPresented: $scanning) {
            QRScannerView { code in
                scanning = false
                guard let code else { return }
                item.otp = code
                if let comps = URLComponents(string: code), let label = comps.path.split(separator: "/").last {
                    let parts = label.removingPercentEncoding?.split(separator: ":") ?? []
                    if item.title.isEmpty, let issuer = comps.queryItems?.first(where: { $0.name == "issuer" })?.value ?? parts.first.map(String.init) { item.title = issuer }
                    if item.username.isEmpty, parts.count > 1 { item.username = String(parts[1]).trimmingCharacters(in: .whitespaces) }
                }
            }
        }
    }

    private func setField(_ label: String, _ value: String?, secret: Bool = false) {
        guard let value, !value.isEmpty else { return }
        if item.fields.isEmpty { item.fields = defaultFields(item.kind) }
        if let i = item.fields.firstIndex(where: { $0.label == label }) { item.fields[i].value = value }
        else { item.fields.append(.init(label: label, value: value, secret: secret)) }
    }

    /// Fills the card from a scan. The security code is never read: type it from the back.
    private func apply(_ r: CardScan.Result) {
        setField("Number", FieldFormat.card(r.number), secret: true)
        setField("Expires", r.expires)
        setField("Name on card", r.name)
        if item.title.isEmpty { item.title = "\(r.brand) •••• \(r.last4)" }
    }

    private func apply(_ r: LicenseScan.Result) {
        setField("Type", "Driver's license")
        setField("Number", r.number, secret: true)
        setField("Name", r.name)
        setField("Expires", r.expires)
        setField("Date of birth", r.birthDate)
        setField("Address", r.address)
        if item.title.isEmpty { item.title = "Driver's license" + (r.state.map { " (\($0))" } ?? "") }
    }

    private func defaultFields(_ k: ItemKind) -> [VaultItem.Field] { k.defaultFields }
    private func builtIn(_ it: VaultItem) -> Set<String> { it.kind.builtInLabels }

    private var draft: VaultItem {
        VaultItem.editDraft(item, password: newPassword, websites: websites.map(\.text), apps: apps)
    }

    /// Unsaved edits, ignoring the blank fields a new card or ID starts with.
    private var hasChanges: Bool { draft != VaultItem.editDraft(original) }

    private func save() {
        guard draft.hasContent else { return }
        store.upsert(VaultItem.finishedEdit(item, password: newPassword, websites: websites.map(\.text), apps: apps))
        dismiss()
    }
}

/// Save in a sheet's toolbar: the prominent amber style where the system has it.
struct SaveButton: View {
    var title = "Save"
    let action: () -> Void
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) { Text(LocalizedStringKey(title)).fontWeight(.semibold).foregroundStyle(Ink.bg) }
                .buttonStyle(.glassProminent).tint(Ink.amber)
        } else {
            Button(title, action: action).fontWeight(.semibold)
        }
    }
}

/// The detail screen shows its own title in the header row, so the bar title is left out.
struct HideBarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.toolbar(removing: .title) } else { content }
    }
}

/// Editing sheets use the full page on the large inner screen instead of a small floating card.
struct PageSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.presentationSizing(.page) } else { content }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
