import Foundation

public struct ClientRevenue: Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public fileprivate(set) var billed: Decimal = 0
    public fileprivate(set) var collected: Decimal = 0
    public fileprivate(set) var outstanding: Decimal = 0
}

public enum AgeBand: String, CaseIterable, Sendable {
    case first = "1–30 days", second = "31–60 days", third = "61–90 days", oldest = "91+ days"

    init(days: Int) {
        self = days <= 30 ? .first : days <= 60 ? .second : days <= 90 ? .third : .oldest
    }
}

public struct OverdueBalance: Sendable, Identifiable {
    public let id: UUID
    public let number: String
    public let client: String
    public let due: Date
    public let days: Int
    public let amount: Decimal
}

public struct MonthlyFlow: Sendable, Identifiable {
    public let id: Date
    public fileprivate(set) var billed: Decimal = 0
    public fileprivate(set) var collected: Decimal = 0
    public fileprivate(set) var deposits: Decimal = 0
    public fileprivate(set) var expenses: Decimal = 0
    public fileprivate(set) var net: Decimal = 0
}

public struct ReportInsights: Sendable {
    public fileprivate(set) var clients: [ClientRevenue] = []
    public fileprivate(set) var overdue: [AgeBand: [OverdueBalance]] = [:]
    public fileprivate(set) var balances: [AgeBand: Decimal] = [:]
    public fileprivate(set) var months: [MonthlyFlow]
}

extension LedgerSnapshot {
    /// Twelve complete calendar months through the selected period close.
    /// Only the client flows use the selected period start. Aging includes older invoices.
    public func insights(period: ReportPeriod, containing date: Date, timeZone: TimeZone,
                         fiscalYearStartMonth: Int = 4) throws -> [String: ReportInsights] {
        let interval = try period.interval(containing: date, in: timeZone, fiscalYearStartMonth: fiscalYearStartMonth)
        let calendar = AccountingCalendar.calendar(in: timeZone)
        let months = try (-12 ... -1).map { offset in
            MonthlyFlow(id: try AccountingCalendar.monthStart(offset, from: interval.end, in: calendar))
        }
        let empty = ReportInsights(months: months)
        var rows: [String: ReportInsights] = [:]
        func month(_ date: Date) -> Int? {
            guard date < interval.end else { return nil }
            return months.lastIndex { $0.id <= date }
        }
        let names = Dictionary(uniqueKeysWithValues: companies.map { ($0.id, $0.name) })
        let payments = Dictionary(grouping: receipts, by: \.invoiceID)
        var clients: [String: [UUID: ClientRevenue]] = [:]
        for invoice in invoices where !invoice.isDraft && invoice.issued < interval.end {
            try Task.checkCancellation()
            let code = invoice.total.currency
            let id = invoice.companyID
            let name = names[id] ?? "Client " + id.uuidString
            var client = clients[code]?[id] ?? ClientRevenue(id: id, name: name)
            if invoice.issued >= interval.start { try client.billed.accumulate(invoice.total.amount) }
            if let i = month(invoice.issued) {
                try rows[code, default: empty].months[i].billed.accumulate(invoice.total.amount)
            }
            for adjustment in invoice.adjustments(before: interval.end) {
                if adjustment.date >= interval.start { try client.billed.accumulate(adjustment.delta) }
                if let i = month(adjustment.date) {
                    try rows[code, default: empty].months[i].billed.accumulate(adjustment.delta)
                }
            }
            var paid = Decimal.zero
            for receipt in payments[invoice.id, default: []] where receipt.receivedAt < interval.end {
                try paid.accumulate(receipt.gross.amount)
                if receipt.receivedAt >= interval.start { try client.collected.accumulate(receipt.gross.amount) }
            }
            let balance = try invoice.adjustedAmount(before: interval.end).subtractingExactly(paid)
            try client.outstanding.accumulate(balance)
            clients[code, default: [:]][id] = client
            if balance > 0, invoice.due < interval.end {
                // Match Ledger.report: an unpaid invoice due on the final day is overdue at close.
                guard let dueDay = calendar.ordinality(of: .day, in: .era, for: invoice.due),
                      let closeDay = calendar.ordinality(of: .day, in: .era, for: interval.end),
                      closeDay > dueDay else { throw LedgerError.invalidDates }
                let days = closeDay - dueDay
                let band = AgeBand(days: days)
                let item = OverdueBalance(id: invoice.id, number: invoice.number ?? invoice.id.uuidString,
                                          client: name, due: invoice.due, days: days, amount: balance)
                rows[code, default: empty].overdue[band, default: []].append(item)
                try rows[code, default: empty].balances[band, default: 0].accumulate(balance)
            }
        }
        for receipt in receipts {
            guard let i = month(receipt.receivedAt) else { continue }
            let code = receipt.gross.currency
            try rows[code, default: empty].months[i].collected.accumulate(receipt.gross.amount)
            if receipt.reference.source.kind == .directBank {
                try rows[code, default: empty].months[i].deposits.accumulate(receipt.net)
            }
        }
        for payout in payouts {
            if let i = month(payout.depositedAt) {
                try rows[payout.bankAmount.currency, default: empty].months[i].deposits.accumulate(payout.bankAmount.amount)
            }
        }
        for item in expenses {
            if let i = month(item.date) {
                try rows[item.money.currency, default: empty].months[i].expenses.accumulate(item.money.amount)
            }
        }
        for (code, accounts) in clients {
            rows[code, default: empty].clients = accounts.values.filter {
                $0.billed > 0 || $0.collected > 0 || $0.outstanding > 0
            }.sorted { ($0.collected, $0.billed, $0.id) > ($1.collected, $1.billed, $1.id) }
        }
        for code in Array(rows.keys) {
            for i in months.indices {
                let flow = rows[code]!.months[i]
                rows[code]!.months[i].net = try flow.deposits.subtractingExactly(flow.expenses)
            }
        }
        return rows
    }
}
