import Foundation
#if !OVERVIEW_BENCHMARK
import LedgerCore
#endif

struct OverviewQuery: Equatable, Sendable {
    let revision: UUID
    let anchor: Date
    let calendar: Calendar
    let period: ReportPeriod
    let fiscalMonth: Int
    let selection: String
    let today: Date

    enum Result: Sendable {
        case empty
        case ready(Summary, OverviewData, String, [String])
    }

    struct Summary: Sendable {
        let interval: DateInterval
        let report: BusinessReport
        let previous: BusinessReport?
        let comparison: String
    }

    var monthCount: Int { period == .month ? 1 : period == .quarter ? 3 : 12 }

    var dateStyle: Date.FormatStyle {
        Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    }

    func periodTitle(_ date: Date) -> String {
        guard period != .month,
              let full = try? period.interval(containing: date, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
        else { return date.formatted(dateStyle.month(.wide).year()) }
        let style = dateStyle.month(.abbreviated).year()
        return full.start.formatted(style) + " – " + full.end.addingTimeInterval(-1).formatted(style)
    }

    private func currencies(_ snapshot: LedgerSnapshot) -> [String] {
        Set(snapshot.invoices.lazy.map(\.total.currency))
            .union(snapshot.expenses.lazy.map(\.money.currency))
            .union(snapshot.payouts.lazy.map(\.bankAmount.currency))
            .union(snapshot.retainers.lazy.map(\.amountPerTerm.currency)).sorted()
    }

    func load(_ snapshot: LedgerSnapshot) throws -> Result {
        try Task.checkCancellation()
        let codes = currencies(snapshot)
        guard let first = codes.first else { return .empty }
        let currency = codes.contains(selection) ? selection : first
        let summary = try summarize(snapshot)
        try Task.checkCancellation()
        let data = OverviewData(snapshot: snapshot, span: summary.interval, currency: currency,
                                calendar: calendar, period: period, now: today)
        return .ready(summary, data, currency, codes)
    }

    private func summarize(_ snapshot: LedgerSnapshot) throws -> Summary {
        let ledger = try snapshot.reconciledLedger()
        let full = try period.interval(containing: anchor, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
        guard let tomorrow = calendar.dateInterval(of: .day, for: today)?.end else { throw LedgerError.invalidDates }
        let future = full.start >= tomorrow
        let span = DateInterval(start: full.start, end: future ? full.end : min(full.end, tomorrow))
        let current = try ledger.report(span)
        try Task.checkCancellation()
        if future { return Summary(interval: span, report: current, previous: nil, comparison: "Future records") }

        // Compare a partial period to the same elapsed month and day, clamping
        // at month end (e.g. March 31 versus February 28).
        let start = try AccountingCalendar.monthStart(-monthCount, from: full.start, in: calendar)
        var end = full.start
        var label = periodTitle(start)
        if span.end < full.end {
            guard let day = calendar.date(byAdding: .month, value: -monthCount, to: span.end.addingTimeInterval(-1)),
                  let cutoff = calendar.dateInterval(of: .day, for: day)?.end else { throw LedgerError.invalidDates }
            end = min(cutoff, full.start)
            label = start.formatted(dateStyle.month(.abbreviated).day()) + " – " + day.formatted(dateStyle.month(.abbreviated).day())
        } else if period == .month {
            label = start.formatted(dateStyle.month(.abbreviated).year())
        }
        return Summary(interval: span, report: current,
                       previous: try? ledger.report(DateInterval(start: start, end: end)), comparison: label)
    }
}

// Indices belong to this immutable snapshot only. Resolve names, invoice state
// and navigation targets on demand as the activity list asks for rows.
struct OverviewData: Sendable {
    enum Source: Equatable, Sendable {
        case payment(Int), invoice(Int), expense(Int), payout(Int)
    }

    struct Entry: Equatable, Sendable {
        let date: Date
        let source: Source
    }

    let snapshot: LedgerSnapshot
    let span: DateInterval
    let cutoff: Date
    let overdueCount: Int
    let latest: Date?
    struct Leader: Sendable, Identifiable {
        let id: UUID
        let name: String
        let amount: Decimal
    }
    let leaders: [Leader]
    let entries: [Entry]
    let points: [FlowPoint]
    private let names: [UUID: String]
    private let companies: [UUID: UUID]
    private let paid: [UUID: Decimal]

    func balanceRows(currency: String, outstanding: Bool) -> [(Invoice, Decimal)] {
        snapshot.invoices.compactMap { invoice in
            guard !invoice.isDraft, invoice.total.currency == currency, invoice.issued < span.end else { return nil }
            let closing = invoice.adjustedAmount(before: span.end)
            let opening = invoice.issued < span.start ? invoice.adjustedAmount(before: span.start) : 0
            let amount = closing - (outstanding ? paid[invoice.id, default: 0] : opening)
            return amount == 0 ? nil : (invoice, amount)
        }
    }

    func client(_ invoiceID: UUID) -> String {
        companies[invoiceID].flatMap { names[$0] } ?? "Unlinked client"
    }

    func state(_ invoice: Invoice) -> String {
        let received = paid[invoice.id, default: 0]
        return invoice.isDraft ? "Draft" : received >= invoice.adjustedAmount(before: span.end) ? "Settled" :
            invoice.due < cutoff ? "Overdue" : received > 0 ? "Partial" : "Issued"
    }

    init(snapshot: LedgerSnapshot, span: DateInterval, currency: String, calendar: Calendar,
         period: ReportPeriod, now: Date) {
        self.snapshot = snapshot
        self.span = span
        cutoff = min(span.end, calendar.startOfDay(for: now))
        overdueCount = snapshot.overdueInvoices(before: cutoff, paidThroughExclusive: span.end, currency: currency).count
        names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        var companies = [UUID: UUID]()
        var paid = [UUID: Decimal]()
        var rows = [Entry]()
        var latest: Date?
        var incoming: [Date: Decimal] = [:], outgoing: [Date: Decimal] = [:]
        func include(_ date: Date) -> Bool {
            latest = max(latest ?? date, date)
            return date >= span.start && date < span.end
        }
        // Preserve the original tie order for records on the same date.
        for (index, item) in snapshot.receipts.enumerated() where item.gross.currency == currency {
            if item.receivedAt < span.end { paid[item.invoiceID, default: 0] += item.gross.amount }
            guard include(item.receivedAt) else { continue }
            rows.append(Entry(date: item.receivedAt, source: .payment(index)))
            if item.reference.source.kind == .directBank {
                incoming[calendar.startOfDay(for: item.receivedAt), default: 0] += item.net
            }
        }
        for (index, item) in snapshot.invoices.enumerated() where item.total.currency == currency {
            companies[item.id] = item.companyID
            if include(item.issued) { rows.append(Entry(date: item.issued, source: .invoice(index))) }
        }
        for (index, item) in snapshot.expenses.enumerated() where item.money.currency == currency && include(item.date) {
            rows.append(Entry(date: item.date, source: .expense(index)))
            outgoing[calendar.startOfDay(for: item.date), default: 0] += item.money.amount
        }
        for (index, item) in snapshot.payouts.enumerated() where item.bankAmount.currency == currency && include(item.depositedAt) {
            rows.append(Entry(date: item.depositedAt, source: .payout(index)))
            incoming[calendar.startOfDay(for: item.depositedAt), default: 0] += item.bankAmount.amount
        }
        var collections: [UUID: Decimal] = [:]
        for entry in rows {
            guard case .payment(let index) = entry.source else { continue }
            let item = snapshot.receipts[index]
            if let client = companies[item.invoiceID] { collections[client, default: 0] += item.gross.amount }
        }
        let labels = names
        leaders = collections.compactMap { id, amount in
            labels[id].map { Leader(id: id, name: $0, amount: amount) }
        }.sorted { $0.amount == $1.amount ? $0.name < $1.name : $0.amount > $1.amount }.prefix(3).map { $0 }
        self.paid = paid
        self.companies = companies
        self.latest = latest
        rows.sort { $0.date > $1.date }
        entries = rows
        let dateStyle = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        let titleStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        var points: [FlowPoint] = []
        var deposits = Decimal.zero, expenses = Decimal.zero
        var day = span.start
        while day < span.end {
            deposits += incoming[day, default: 0]
            expenses += outgoing[day, default: 0]
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            if period == .month || next >= span.end || (period == .quarter && calendar.component(.weekday, from: next) == calendar.firstWeekday)
                || (period == .year && calendar.component(.day, from: next) == 1) {
                let style = period == .year ? dateStyle.month(.abbreviated) : dateStyle.month(.abbreviated).day()
                points.append(FlowPoint(id: day.formatted(style), title: day.formatted(titleStyle),
                                        deposits: deposits, expenses: expenses))
            }
            day = next
        }
        self.points = points
    }
}

struct FlowPoint: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let deposits: Decimal
    let expenses: Decimal
    var net: Decimal { deposits - expenses }
}
