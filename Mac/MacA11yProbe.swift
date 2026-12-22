#if DEBUG
import AppKit
import SwiftUI

/// Debug builds only, VAULT_TEST_MODE=1 and VAULT_TEST_A11Y=1: draws every main Mac screen of the
/// throwaway test vault in a window placed off screen, walks what VoiceOver would read, and prints one
/// line per control that has no name ("A11Y <screen> | <role> | <what is known about it>"), then a
/// count of controls checked per screen. Nothing appears on screen.
@MainActor enum MacA11yProbe {
    static func run(_ store: VaultStore) async {
        // Ask SwiftUI to build its full accessibility tree, as it does when VoiceOver is running.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
        let sync = Sync(store: store)
        let ai = AIBroker(store: store)
        let browser = BrowserBroker(store: store)
        let login = store.items.first { $0.kind == .login && !$0.otp.isEmpty } ?? store.items[0]
        func host<V: View>(_ v: V) -> AnyView {
            AnyView(v.environmentObject(store).environmentObject(sync).environmentObject(ai).environmentObject(browser)
                .frame(width: 1040, height: 700).vaultAppearance())
        }
        var screens: [(String, AnyView)] = [
            ("Logins list and detail", host(MacMain(section: .kind(.login), selected: login.id))),
            ("Cards", host(MacMain(section: .kind(.card)))),
            ("Trash", host(MacMain(section: .trash))),
            ("Health", host(MacMain(section: .health))),
            ("Claude access", host(MacMain(section: .claude))),
            ("Chrome access", host(MacMain(section: .chrome))),
            ("Settings", host(MacMain(section: .settings))),
            ("Edit login", host(MacEdit(item: login, isNew: false) { _ in })),
            ("New login", host(MacEdit(item: VaultItem(kind: .login), isNew: true) { _ in })),
            ("Password generator", host(MacGeneratorWindow())),
        ]
        var problems = 0
        for (name, view) in screens { problems += await audit(name, view) }
        store.lock()
        problems += await audit("Unlock", host(MacUnlock()))
        store.eraseEverything()
        problems += await audit("First-run setup", host(MacSetup()))
        screens.removeAll()
        print("A11Y_DONE problems=\(problems)")
    }

    private static let interactive: Set<NSAccessibility.Role> = [.button, .checkBox, .radioButton, .popUpButton, .menuButton,
        .textField, .slider, .link, .comboBox, .incrementor, .disclosureTriangle]

    private static func audit(_ name: String, _ view: AnyView) async -> Int {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1040, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        var checked = 0, missing = 0
        var roles: [String: Int] = [:]
        // SwiftUI's elements answer the method-based accessibility API (accessibilityRole() and so
        // on); AppKit views answer both. Ask through the methods, falling back to the attribute API.
        func ask(_ e: NSObject, _ sel: String, _ attr: NSAccessibility.Attribute) -> Any? {
            let s = Selector(sel)
            if e.responds(to: s), let v = e.perform(s)?.takeUnretainedValue() { return v }
            return e.accessibilityAttributeValue(attr)
        }
        func text(_ e: NSObject, _ sel: String, _ attr: NSAccessibility.Attribute) -> String {
            let v = ask(e, sel, attr)
            return (v as? String) ?? (v as? NSAttributedString)?.string ?? ""
        }
        func walk(_ o: Any, depth: Int, inScrollBar: Bool = false) {
            guard depth < 80, let e = o as? NSObject else { return }
            let roleName = text(e, "accessibilityRole", .role)
            let role = roleName.isEmpty ? nil : NSAccessibility.Role(rawValue: roleName)
            roles[roleName.isEmpty ? "nil" : roleName, default: 0] += 1
            let label = text(e, "accessibilityLabel", .description), title = text(e, "accessibilityTitle", .title)
            if ProcessInfo.processInfo.environment["VAULT_TEST_A11Y_DUMP"] == name {
                print("DUMP \(String(repeating: " ", count: depth))\(roleName) '\(title)' '\(label)'")
            }
            // A scroll bar's own arrow buttons belong to AppKit and VoiceOver names them itself.
            if let role, interactive.contains(role), !inScrollBar {
                checked += 1
                let words = [label, title, text(e, "accessibilityPlaceholderValue", .placeholderValue), text(e, "accessibilityHelp", .help)]
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let value = role == .textField ? "" : text(e, "accessibilityValue", .value)
                if words.isEmpty && value.isEmpty {
                    missing += 1
                    print("A11Y \(name) | \(role.rawValue) | no name | id=\(text(e, "accessibilityIdentifier", .identifier))")
                }
            }
            var kids = (ask(e, "accessibilityChildren", .children) as? [Any]) ?? []
            if kids.isEmpty { kids = (e.accessibilityAttributeValue(.contents) as? [Any]) ?? [] }
            if kids.isEmpty, let v = e as? NSView { kids = v.subviews }
            for c in kids { walk(c, depth: depth + 1, inScrollBar: inScrollBar || role == .scrollBar) }
        }
        walk(window.contentView as Any, depth: 0)
        if ProcessInfo.processInfo.environment["VAULT_TEST_A11Y_DUMP"] != nil { print("ROLES \(name) \(roles)") }
        print("A11Y_SCREEN \(name) | controls=\(checked) | unnamed=\(missing)")
        window.orderOut(nil); window.contentView = nil
        return missing
    }
}
#endif

#if DEBUG
/// Debug builds only, VAULT_TEST_MODE=1 and VAULT_TEST_MAC_FLOWS=1: works the Mac screens of the
/// throwaway test vault the way VoiceOver or keyboard users do: finds each field and button by its
/// accessible name, types into fields and presses buttons, all in a window placed off screen.
/// Prints "FLOW PASS|FAIL <name>" lines, then "FLOWS_DONE".
@MainActor enum MacFlowProbe {
    @MainActor final class Host {
        let window: NSWindow
        init<V: View>(_ view: V, store: VaultStore) {
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1040, height: 760),
                              styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view.environmentObject(store).environmentObject(Sync(store: store))
                .frame(width: 1040, height: 760))
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFrontRegardless()
        }
        func close() { window.orderOut(nil); window.contentView = nil }

        private func label(_ e: NSObject) -> String {
            for sel in ["accessibilityLabel", "accessibilityTitle"] {
                let s = Selector(sel)
                if e.responds(to: s), let v = e.perform(s)?.takeUnretainedValue() as? String, !v.isEmpty { return v }
            }
            return ""
        }
        private func children(_ e: NSObject) -> [NSObject] {
            let s = Selector("accessibilityChildren")
            var kids = (e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? [Any] : nil) ?? []
            if kids.isEmpty, let v = e as? NSView { kids = v.subviews }
            return kids.compactMap { $0 as? NSObject }
        }
        /// The first element (depth first) whose accessible name is `name`.
        func find(_ name: String, in root: NSObject? = nil) -> NSObject? {
            var stack: [NSObject] = [root ?? window.contentView!]
            while let e = stack.popLast() {
                if label(e) == name { return e }
                stack.append(contentsOf: children(e).reversed())
            }
            return nil
        }
        func press(_ name: String) -> Bool {
            guard let e = find(name) else { return false }
            if e.responds(to: Selector("accessibilityPerformPress")) { _ = e.perform(Selector("accessibilityPerformPress")); return true }
            e.accessibilityPerformAction(.press); return true
        }
        /// Types into the text field named `name`, as the keyboard would (through the field editor).
        func type(_ text: String, into name: String) -> Bool {
            guard let e = find(name) else { return false }
            var views: [NSView] = []
            func collect(_ v: NSView) { if v is NSTextField { views.append(v) }; v.subviews.forEach(collect) }
            collect(window.contentView!)
            // The AppKit text field behind the named element: the element itself, or the one at its spot.
            let frame = (e.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
            guard let tf = (e as? NSTextField) ?? views.first(where: { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)).intersects(frame) == true }) as? NSTextField
            else { return false }
            window.makeFirstResponder(tf)
            guard let editor = tf.currentEditor() as? NSTextView else { return false }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            return true
        }
    }

    static func settle() async { try? await Task.sleep(nanoseconds: 500_000_000) }

    static func run(_ store: VaultStore) async {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print("FLOW \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : "  " + detail)") }

        // Add a login.
        var savedID: UUID?
        var h = Host(MacEdit(item: VaultItem(kind: .login), isNew: true) { savedID = $0 }, store: store)
        await settle()
        let typed = h.type("Flow test site", into: "Title") && h.type("flow@example.com", into: "Username or email")
            && h.type("flow-Test-only-42", into: "Password")
        await settle()
        let pressedSave = h.press("Save")
        await settle()
        let added = store.items.first { $0.title == "Flow test site" }
        check("add: type title, username and password, press Save", typed && pressedSave && added?.username == "flow@example.com"
              && added?.password == "flow-Test-only-42" && savedID == added?.id, "typed=\(typed) save=\(pressedSave)")
        h.close()

        // Edit it.
        if let added {
            h = Host(MacEdit(item: added, isNew: false) { _ in }, store: store)
            await settle()
            let t = h.type("flow-edited@example.com", into: "Username or email")
            await settle()
            _ = h.press("Save"); await settle()
            let now = store.items.first { $0.id == added.id }
            check("edit: change the username, press Save", t && now?.username == "flow-edited@example.com")
            h.close()
        } else { check("edit: change the username, press Save", false, "nothing to edit") }

        // Trash and restore it from the Trash screen.
        if let added {
            store.delete(added.id)
            check("trash: the login moves to Trash", store.items.first { $0.id == added.id } == nil
                  && store.trashedItems.contains { $0.id == added.id })
            h = Host(MacMain(section: .trash), store: store)
            await settle()
            let restored = h.press("Restore"); await settle()
            check("trash: press Restore brings it back", restored && store.items.contains { $0.id == added.id })
            h.close()
        }

        // Import a CSV export. The file picker is the system's own, so the file is handed to the review
        // screen here; from there it is the same screen and button you use.
        let csv = "username,title,password,note,url,category,otpSecret\nimport@example.com,Imported site,import-Only-Test-7,,https://imported.example.test,,\n"
        if let result = try? DashlaneImport.read(data: Data(csv.utf8), filename: "export.csv") {
            var finished = false
            h = Host(MacExchangeReview(result: result) { finished = true }, store: store)
            await settle()
            let moved = h.press("Move 1 Item"); await settle()
            check("import: review the export, press Move 1 Item", moved && finished
                  && store.items.contains { $0.title == "Imported site" && $0.username == "import@example.com" })
            h.close()
        } else { check("import: review the export, press Move 1 Item", false, "could not read the file") }

        // Erase: prove it's you with the master password, then erase.
        var proved = false
        h = Host(MacEraseProof { proved = true }, store: store)
        await settle()
        let t = h.type(TestSeed.master, into: "Master password"); await settle()
        _ = h.press("Continue")
        for _ in 0..<20 where !proved { await settle() }
        check("erase: master password, press Continue", t && proved)
        h.close()
        if proved { store.eraseEverything() }
        check("erase: the vault is gone from this Mac", store.state == .empty && store.items.isEmpty)
        print("FLOWS_DONE")
    }
}
#endif
