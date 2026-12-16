import Foundation

/// Ephemeral suggestions only. Neither raw OCR text nor inferred values become
/// ledger fields until the user reviews the expense and records it.
public struct ReceiptSuggestions: Sendable {
    public let merchant: String?
    public let date: Date?
    public let amount: String?
    public let currency: String?
    public let includedGST: String?
    public let category: ExpenseCategory?

    public static func category(for text: String) -> ExpenseCategory? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        let candidates: [(ExpenseCategory, Set<String>)] = [
            (.hosting, ["hosting", "server", "domain", "cloudflare", "digitalocean", "aws"]),
            (.software, ["software", "license", "licence", "saas", "adobe", "figma", "github", "openai", "notion", "jetbrains"]),
            (.travel, ["hotel", "flight", "airlines", "uber", "taxi", "railway"]),
            (.equipment, ["monitor", "keyboard", "laptop", "macbook", "printer"]),
            (.office, ["stationery", "paper", "office"]),
            (.marketing, ["ads", "advertising", "marketing"]),
            (.contractors, ["contractor", "freelancer"]),
            (.services, ["consultancy", "legal", "accounting"])
        ]
        return candidates.first { !$0.1.isDisjoint(with: words) }?.0
    }

    public init(lines: [String], calendar: Calendar) {
        let rows = lines.prefix(500).map { String($0.prefix(300)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let text = rows.joined(separator: " ")
        let upper = text.uppercased()
        let tokens = Set(upper.split { !$0.isLetter }.map(String.init))
        let currencies = Set(["INR", "USD", "EUR", "GBP", "CAD", "AUD", "SGD", "AED", "JPY"].filter(tokens.contains))
            .union(["₹": "INR", "€": "EUR", "£": "GBP"].compactMap { upper.contains($0.key) ? $0.value : nil })
        let code = currencies.count == 1 ? currencies.first : nil
        currency = code
        category = Self.category(for: text)
        merchant = rows.prefix(4).first { row in
            let line = row.lowercased()
            return row.count <= 90 && row.contains(where: \.isLetter) && !line.contains("@") &&
                !["invoice", "receipt", "bill to", "gstin", "total", "date", "original", "cash memo", "tax id"]
                    .contains(where: { line.contains($0) })
        }
        let dateRows = rows.filter { !$0.lowercased().contains("due") }
        let ordered = dateRows.filter { $0.lowercased().contains("date") } + dateRows
        date = ordered.lazy.compactMap { Self.parseDate($0, calendar: calendar) }.first

        var totals = Set<String>()
        var taxes = [String: [Decimal]]()
        for row in rows {
            let line = row.uppercased()
            guard let value = Self.lastAmount(line) else { continue }
            if let match = line.firstMatch(of: /\b(CGST|SGST|UTGST|IGST|GST)\b/),
               !line.contains("INCLUDING"), !line.contains("INCL.") {
                taxes[String(match.1), default: []].append(value.amount)
            } else if line.contains(/\b(GRAND TOTAL|TOTAL AMOUNT|AMOUNT PAID|TOTAL PAID|NET PAYABLE|AMOUNT PAYABLE|TOTAL)\b/),
                      !line.contains("SUB TOTAL"), !line.contains("SUB-TOTAL"),
                      !line.contains("TAX"), !line.contains("DISCOUNT") {
                totals.insert(value.decimalText)
            }
        }
        let total = totals.count == 1 ? totals.first : nil
        amount = total
        var gst: Decimal?
        if taxes.count == 1, let aggregate = taxes["GST"], aggregate.count == 1 {
            gst = aggregate[0]
        } else if taxes.count == 1, let igst = taxes["IGST"], igst.count == 1 {
            gst = igst[0]
        } else if taxes.count == 2, let central = taxes["CGST"], central.count == 1,
                  let local = taxes["SGST"] ?? taxes["UTGST"], local.count == 1 {
            gst = try? central[0].addingExactly(local[0])
        }
        if code == "INR", let gst, let total, let gross = try? Money(exactText: total, currency: "INR"),
           gst < gross.amount {
            includedGST = try? Money(gst, "INR").decimalText
        } else {
            includedGST = nil
        }
    }

    private static func lastAmount(_ text: String) -> Money? {
        guard !text.contains(/[-−]\s*[₹$€£]?\s*[0-9]/),
              let match = text.firstMatch(of: /(?:^|[\s:₹$€£])((?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,2}(?:,[0-9]{2})+,[0-9]{3})(?:\.[0-9]{1,2})?)\s*(?:INR|USD|GBP|EUR|JPY|SGD|AUD|CAD|AED)?$/) else { return nil }
        return try? Money(exactText: String(match.1).replacingOccurrences(of: ",", with: ""), currency: "INR")
    }

    private static func parseDate(_ text: String, calendar: Calendar) -> Date? {
        guard let match = text.firstMatch(of: /\b([0-9]{1,4})[-\/.]([0-9]{1,2})[-\/.]([0-9]{1,4})\b/),
              let first = Int(match.1), let month = Int(match.2), let last = Int(match.3) else { return nil }
        let year = match.1.count == 4 ? first : last
        let day = match.1.count == 4 ? last : first
        guard year >= 1900, year <= 2100, let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.day, from: date) == day, calendar.component(.month, from: date) == month else { return nil }
        return date
    }
}

extension LedgerSnapshot {
    public enum DuplicateExpense: Sendable, Equatable { case sameFile, sameAmountAndDay }

    public func possibleDuplicateExpense(receipt: ExpenseReceipt?, amount: Money?, date: Date,
                                         calendar: Calendar) -> DuplicateExpense? {
        if let receipt, expenseReceipts.contains(where: { $0.data == receipt.data }) { return .sameFile }
        if let amount, expenses.contains(where: { $0.money == amount && calendar.isDate($0.date, inSameDayAs: date) }) {
            return .sameAmountAndDay
        }
        return nil
    }

    public var softwareSubscriptions: [Expense] {
        latestRecurringExpenses.filter { $0.category == .software }
    }

    /// Annualized at the last confirmed rate, separate from historical cash.
    public func annualSoftwareCommitments(in calendar: Calendar) throws -> [String: Decimal] {
        var totals: [String: Decimal] = [:]
        for item in softwareSubscriptions {
            guard let schedule = item.schedule, schedule.nextDate(in: calendar) != nil else { continue }
            for _ in 0..<(12 / schedule.cadence.rawValue) {
                try totals[item.money.currency, default: 0].accumulate(item.money.amount)
            }
        }
        return totals
    }
}
