import Foundation

/// Tidy formatting for card numbers, Social Security numbers and dates of birth,
/// applied as you type, on save, and when shown (so older items look right too).
enum FieldFormat {
    static func apply(_ value: String, label: String, kind: ItemKind, idType: String = "") -> String {
        let l = label.lowercased()
        if kind == .card && (l == "number" || l.contains("card number")) { return card(value) }
        if l.contains("social") || l.contains("ssn") || (kind == .identity && l == "number" && isSSNType(idType)) { return ssn(value) }
        if l.contains("birth") || l == "dob" || l.contains("birthday") { return date(value) }
        return value
    }

    static func isSSNType(_ t: String) -> Bool { let s = t.lowercased(); return s.contains("social") || s.contains("ssn") }

    /// "4111111111111111" -> "4111 1111 1111 1111"; American Express "3782 822463 10005".
    static func card(_ v: String) -> String {
        let d = v.filter(\.isNumber)
        guard !d.isEmpty, d.count <= 19, v.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) else { return v }
        let groups: [Int]
        if d.hasPrefix("34") || d.hasPrefix("37") { groups = [4, 6, 5] }
        else if d.count == 14 && (d.hasPrefix("36") || d.hasPrefix("38") || d.hasPrefix("30")) { groups = [4, 6, 4] }
        else { groups = Array(repeating: 4, count: 5) }
        return split(d, groups, " ")
    }

    /// "123456789" -> "123-45-6789"
    static func ssn(_ v: String) -> String {
        let d = v.filter(\.isNumber)
        guard !d.isEmpty, d.count <= 9, v.allSatisfy({ $0.isNumber || $0 == "-" || $0 == " " }) else { return v }
        return split(d, [3, 2, 4], "-")
    }

    /// Any common way of writing a date -> the order this device's region uses: "MM/DD/YYYY" in the
    /// United States, "DD/MM/YYYY" in Spain, Mexico and most other places. Short forms are read in that
    /// same order. Leaves it alone if it can't tell. (Formatting never changes an already tidy date.)
    static func date(_ v: String, locale: Locale = .current) -> String {
        let dayFirst = dayFirst(locale)
        let t = v.trimmingCharacters(in: .whitespaces)
        let parts = t.split(whereSeparator: { !$0.isNumber }).map(String.init)
        var m = 0, d = 0, y = 0
        if parts.count == 1, let p = parts.first, p.count == 8 {
            if p.hasPrefix("19") || p.hasPrefix("20"), let mm = Int(p.dropFirst(4).prefix(2)), mm <= 12 {   // YYYYMMDD
                y = Int(p.prefix(4))!; m = mm; d = Int(p.suffix(2))!
            } else {   // MMDDYYYY or DDMMYYYY
                let a = Int(p.prefix(2))!, b = Int(p.dropFirst(2).prefix(2))!
                (m, d) = dayFirst ? (b, a) : (a, b); y = Int(p.suffix(4))!
            }
        } else if parts.count == 3 {
            if parts[0].count == 4 { y = Int(parts[0]) ?? 0; m = Int(parts[1]) ?? 0; d = Int(parts[2]) ?? 0 }   // 1980-04-01
            else {
                let a = Int(parts[0]) ?? 0, b = Int(parts[1]) ?? 0
                (m, d) = dayFirst ? (b, a) : (a, b); y = Int(parts[2]) ?? 0
            }
            if parts[0].count != 4 && parts[2].count == 2 {   // 4/1/80 -> 1980, 4/1/05 -> 2005
                let now = Calendar.current.component(.year, from: Date()) % 100
                y += y > now ? 1900 : 2000
            }
        } else { return v }
        guard (1...12).contains(m), (1...31).contains(d), (1900...2100).contains(y) else { return v }
        return dayFirst ? String(format: "%02d/%02d/%04d", d, m, y) : String(format: "%02d/%02d/%04d", m, d, y)
    }

    /// Whether the region writes the day before the month (Spain, Mexico, UK...) or not (United States).
    static func dayFirst(_ locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "MMddyyyy", options: 0, locale: locale) ?? "MM/dd/yyyy"
        guard let d = pattern.firstIndex(of: "d"), let m = pattern.firstIndex(of: "M") else { return false }
        return d < m
    }

    private static func split(_ d: String, _ groups: [Int], _ sep: String) -> String {
        var out: [String] = [], rest = Substring(d)
        for g in groups where !rest.isEmpty { out.append(String(rest.prefix(g))); rest = rest.dropFirst(g) }
        if !rest.isEmpty { out.append(String(rest)) }
        return out.joined(separator: sep)
    }
}

extension VaultItem {
    /// This item's fields with tidy formatting applied.
    var formattedFields: [Field] {
        let type = fields.first(where: { $0.label == "Type" })?.value ?? ""
        return fields.map { f in var c = f; c.value = FieldFormat.apply(f.value, label: f.label, kind: kind, idType: type); return c }
    }
}

extension ItemKind {
    /// The fields a new item of this kind starts with. Any other field is a custom one you named.
    var defaultFields: [VaultItem.Field] {
        switch self {
        case .card: return [.init(label: "Name on card", value: ""), .init(label: "Number", value: "", secret: true),
                            .init(label: "Expires", value: ""), .init(label: "Security code", value: "", secret: true)]
        case .bank: return [.init(label: "Bank", value: ""), .init(label: "Routing number", value: "", secret: true),
                            .init(label: "Account number", value: "", secret: true)]
        case .identity: return [.init(label: "Type", value: ""), .init(label: "Number", value: "", secret: true),
                                .init(label: "Name", value: ""), .init(label: "Expires", value: "")]
        case .personal: return [.init(label: "Name", value: ""), .init(label: "Email", value: ""), .init(label: "Phone", value: ""),
                                .init(label: "Address", value: "")]
        case .login, .note: return []
        }
    }

    /// Labels of the built-in fields, which keep their fixed names and formatting in the editor.
    var builtInLabels: Set<String> { Set(defaultFields.map(\.label)) }
}
