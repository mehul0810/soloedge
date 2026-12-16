import Foundation

public struct PaymentFollowUp: Identifiable, Sendable {
    public let id: UUID
    public let client: String
    public let number: String
    public let due: Date
    public let balance: Money
    public let timeZone: TimeZone

    public func message(calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMM yyyy"
        return """
        Hello \(client),

        I’m following up on invoice \(number), due on \(formatter.string(from: due)). The outstanding balance is \(balance.currency) \(balance.decimalText). Could you confirm the expected payment date?

        If you’ve already paid, please share the payment reference so I can match it. Thank you.
        """
    }

    /// The calendar entry deliberately excludes client details, amounts and ledger IDs.
    public func calendarFile(on day: Date, calendar: Calendar, now: Date = .now) -> Data {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyyMMdd"
        let date = format.string(from: day)
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let rows = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//SoloEdge//Follow Up//EN",
                    "BEGIN:VEVENT", "UID:\(UUID().uuidString)@soloedge.local",
                    "DTSTAMP:\(format.string(from: now))", "DTSTART;VALUE=DATE:\(date)",
                    "SUMMARY:Follow up on invoice \(number)", "CLASS:PRIVATE", "TRANSP:TRANSPARENT",
                    "END:VEVENT", "END:VCALENDAR", ""]
        return Data(rows.joined(separator: "\r\n").utf8)
    }
}

extension LedgerSnapshot {
    public func followUps(at now: Date, calendar: Calendar) throws -> [PaymentFollowUp] {
        let names = Dictionary(uniqueKeysWithValues: companies.map { ($0.id, $0.name) })
        guard let end = calendar.dateInterval(of: .day, for: now)?.end else { throw LedgerError.invalidDates }
        var paid = [UUID: Decimal]()
        for receipt in receipts where receipt.receivedAt < end {
            paid[receipt.invoiceID] = try paid[receipt.invoiceID, default: 0].addingExactly(receipt.gross.amount)
        }
        return try invoices.compactMap { invoice -> PaymentFollowUp? in
            guard !invoice.isDraft, let number = invoice.number else { return nil }
            var local = calendar
            local.timeZone = invoice.issuanceZone.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
            guard invoice.due < local.startOfDay(for: now) else { return nil }
            let remaining = try invoice.adjustedAmount(before: end).subtractingExactly(paid[invoice.id, default: 0])
            guard remaining > 0 else { return nil }
            return PaymentFollowUp(id: invoice.id, client: names[invoice.companyID] ?? "there",
                                   number: number, due: invoice.due, balance: try Money(remaining, invoice.total.currency),
                                   timeZone: local.timeZone)
        }.sorted { $0.due < $1.due }
    }
}
