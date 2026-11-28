import Foundation

/// Reads a payment card from text the camera saw (on-device text recognition).
/// Pure logic, no camera, so it can be unit tested.
enum CardScan {
    struct Result: Equatable {
        var number: String          // digits only
        var expires: String?        // "MM/YY"
        var name: String?
        var brand: String { CardScan.brand(number) }
        var last4: String { String(number.suffix(4)) }
    }

    /// Looks through every line seen so far and returns the card, once a number passes the Luhn check.
    static func parse(_ lines: [String]) -> Result? {
        guard let number = findNumber(lines) else { return nil }
        return Result(number: number, expires: findExpiry(lines), name: findName(lines))
    }

    // MARK: Number

    static func findNumber(_ lines: [String]) -> String? {
        var candidates: [String] = []
        for line in lines {
            let fixed = line.uppercased()
                .replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "I", with: "1")
                .replacingOccurrences(of: "L", with: "1").replacingOccurrences(of: "S", with: "5").replacingOccurrences(of: "B", with: "8")
            // Groups of digits separated by spaces or dashes on one line.
            let digits = fixed.filter { $0.isNumber }
            let groups = fixed.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
            if groups.allSatisfy({ $0.allSatisfy(\.isNumber) }), (13...19).contains(digits.count) { candidates.append(digits) }
            else {
                // A number inside a longer line: take the longest run of digits and spaces.
                var run = "", best = ""
                for ch in fixed {
                    if ch.isNumber || ch == " " { run.append(ch) } else { if run.filter(\.isNumber).count > best.filter(\.isNumber).count { best = run }; run = "" }
                }
                if run.filter(\.isNumber).count > best.filter(\.isNumber).count { best = run }
                let d = best.filter(\.isNumber)
                if (13...19).contains(d.count) { candidates.append(d) }
            }
        }
        // A card number split across two recognised lines (common with 4 + 4 + 4 + 4 groups).
        let shortGroups = lines.map { $0.filter { !$0.isWhitespace } }.filter { $0.count == 4 && $0.allSatisfy(\.isNumber) }
        if shortGroups.count >= 4 { candidates.append(shortGroups.prefix(4).joined()) }
        return candidates.first(where: { luhn($0) && brand($0) != "Card" }) ?? candidates.first(where: luhn)
    }

    static func luhn(_ s: String) -> Bool {
        let d = s.compactMap { $0.wholeNumberValue }
        guard (13...19).contains(d.count) else { return false }
        var sum = 0
        for (i, n) in d.reversed().enumerated() { sum += i % 2 == 1 ? (n * 2 > 9 ? n * 2 - 9 : n * 2) : n }
        return sum % 10 == 0
    }

    static func brand(_ n: String) -> String {
        let p2 = Int(n.prefix(2)) ?? 0, p4 = Int(n.prefix(4)) ?? 0, p6 = Int(n.prefix(6)) ?? 0
        if n.hasPrefix("4") { return "Visa" }
        if (51...55).contains(p2) || (2221...2720).contains(p4) { return "Mastercard" }
        if p2 == 34 || p2 == 37 { return "American Express" }
        if n.hasPrefix("6011") || n.hasPrefix("65") || (644...649).contains(Int(n.prefix(3)) ?? 0) || (622126...622925).contains(p6) { return "Discover" }
        if (3528...3589).contains(p4) { return "JCB" }
        if p2 == 36 || p2 == 38 || (300...305).contains(Int(n.prefix(3)) ?? 0) { return "Diners Club" }
        return "Card"
    }

    // MARK: Expiry

    /// The latest MM/YY (or MM/YYYY) date on the card; "valid from" dates are earlier, so the latest wins.
    static func findExpiry(_ lines: [String]) -> String? {
        let re = try! NSRegularExpression(pattern: #"(?<!\d)(0[1-9]|1[0-2])\s?[/\-]\s?(20\d{2}|\d{2})(?!\d)"#)
        var best: (Int, String)?
        for line in lines {
            let ns = line as NSString
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let mm = ns.substring(with: m.range(at: 1)), yRaw = ns.substring(with: m.range(at: 2))
                let yy = yRaw.count == 4 ? String(yRaw.suffix(2)) : yRaw
                guard let y = Int(yy), let mo = Int(mm), y >= 15, y <= 60 else { continue }
                let key = y * 100 + mo
                if best == nil || key > best!.0 { best = (key, "\(mm)/\(yy)") }
            }
        }
        return best?.1
    }

    // MARK: Name

    static let notNames: Set<String> = ["VISA", "MASTERCARD", "DEBIT", "CREDIT", "BANK", "VALID", "THRU", "FROM", "MEMBER", "SINCE",
        "PLATINUM", "GOLD", "SIGNATURE", "REWARDS", "BUSINESS", "WORLD", "ELITE", "INFINITE", "PREFERRED", "EXPRESS", "AMERICAN",
        "CARD", "CHASE", "CITI", "CAPITAL", "ONE", "WELLS", "FARGO", "DISCOVER", "SAPPHIRE", "RESERVE", "FREEDOM", "UNLIMITED",
        "CASH", "BACK", "MILES", "TRAVEL", "GOOD", "EXPIRES", "EXP", "AUTHORIZED", "SIGNATURE", "NOT", "TRANSFERABLE", "CONTACTLESS",
        "INTERNATIONAL", "BANCO", "SECURITY", "CODE", "CUSTOMER", "SERVICE", "ELECTRONIC", "USE", "ONLY", "PREPAID", "MASTER", "CLASSIC",
        "STANDARD", "PREMIER", "SELECT", "COMPANY", "CORPORATE", "LLC", "INC", "UNION", "CREDIT", "FEDERAL", "SAVINGS", "AMEX", "BLUE"]

    /// Two to four words of letters only, not card words: "DAVID A MILLER".
    static func findName(_ lines: [String]) -> String? {
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            let words = t.split(separator: " ").map(String.init)
            guard (2...4).contains(words.count), t.count <= 26,
                  words.allSatisfy({ w in w.allSatisfy { $0.isLetter || $0 == "." || $0 == "'" || $0 == "-" } }),
                  t == t.uppercased(),
                  !words.contains(where: { notNames.contains($0.replacingOccurrences(of: ".", with: "")) }),
                  words.filter({ $0.count >= 2 }).count >= 2 else { continue }
            return words.map { $0.prefix(1) + $0.dropFirst().lowercased() }.joined(separator: " ")
        }
        return nil
    }
}

/// Reads a US or Canadian driver's license or state ID from the PDF417 barcode on the back
/// (AAMVA format). Pure logic, so it can be unit tested.
enum LicenseScan {
    struct Result: Equatable {
        var name: String?
        var number: String?
        var expires: String?     // MM/DD/YYYY
        var birthDate: String?   // MM/DD/YYYY
        var state: String?
        var address: String?
    }

    static func parse(_ raw: String) -> Result? {
        guard raw.contains("ANSI") || raw.contains("AAMVA") || raw.contains("DAQ") else { return nil }
        var f = [String: String]()
        for line in raw.components(separatedBy: CharacterSet(charactersIn: "\n\r\u{1e}")) {
            var l = line
            // The header line ends with the subfile type and the first field: "...ZF03200008DLDAQD1234".
            if l.contains("ANSI") || l.contains("AAMVA") || l.hasPrefix("DLD") || l.hasPrefix("IDD") {
                for tag in ["DLD", "IDD"] {
                    if let r = l.range(of: tag, options: .backwards) { l = String(l[l.index(r.lowerBound, offsetBy: 2)...]); break }
                }
            }
            guard l.count > 3 else { continue }
            let code = String(l.prefix(3)), value = String(l.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if code.allSatisfy({ $0.isLetter && $0.isUppercase }), f[code] == nil, !value.isEmpty { f[code] = value }
        }
        guard f["DAQ"] != nil || f["DCS"] != nil else { return nil }
        func cap(_ s: String?) -> String? { s.map { $0.lowercased().split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") } }
        let first = cap(f["DAC"] ?? f["DCT"]?.split(separator: ",").first.map(String.init))
        let middle = cap(f["DAD"].flatMap { $0 == "NONE" ? nil : $0 })
        let last = cap(f["DCS"])
        let name = [first, middle, last].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let street = [f["DAG"], f["DAI"], f["DAJ"], f["DAK"].map { String($0.prefix(5)) }].compactMap { $0 }.joined(separator: ", ")
        return Result(name: name.isEmpty ? nil : name, number: f["DAQ"], expires: date(f["DBA"]), birthDate: date(f["DBB"]),
                      state: f["DAJ"], address: street.isEmpty ? nil : cap(street))
    }

    /// AAMVA dates are MMDDYYYY in the US and YYYYMMDD in Canada.
    static func date(_ s: String?) -> String? {
        guard let s, s.count == 8, s.allSatisfy(\.isNumber) else { return nil }
        if s.hasPrefix("19") || s.hasPrefix("20") {
            let y = s.prefix(4), m = s.dropFirst(4).prefix(2), d = s.suffix(2)
            if Int(m) ?? 0 <= 12 { return "\(m)/\(d)/\(y)" }
        }
        return "\(s.prefix(2))/\(s.dropFirst(2).prefix(2))/\(s.suffix(4))"
    }
}
