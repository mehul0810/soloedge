import Foundation

enum PerformanceOverview {
    static func measure(_ snapshot: LedgerSnapshot, months: [DateInterval], calendar: Calendar) throws -> Double {
        let june = months[5]
        func query(_ span: DateInterval, _ currency: String, now: Date) -> OverviewQuery {
            OverviewQuery(revision: snapshot.revision, anchor: span.start, calendar: calendar, period: .month,
                          fiscalMonth: 4, selection: currency, today: calendar.startOfDay(for: now))
        }
        let request = query(june, "USD", now: june.end)
        let ledger = try snapshot.reconciledLedger()
        let juneReport = try ledger.report(june)
        let mayReport = try ledger.report(months[4])
        let overdue = snapshot.overdueInvoices(before: june.end, paidThroughExclusive: june.end, currency: "USD").count
        var runtimes = [Double]()
        // Warm once. Time only the same projection the workspace uses. Assertions run outside each sample.
        for pass in 0...5 {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try request.load(snapshot)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            guard case let .ready(summary, data, currency, codes) = result else { preconditionFailure() }
            precondition(currency == "USD" && codes == ["INR", "USD"])
            precondition(summary.interval == june && data.overdueCount == overdue)
            precondition(summary.previous?.bankDeposits == mayReport.bankDeposits)
            precondition(summary.report.bankDeposits == juneReport.bankDeposits)
            precondition(data.points.last?.deposits == juneReport.bankDeposits["USD", default: 0])
            precondition(data.points.last?.expenses == (juneReport.cashActivity["USD"]?.expenses ?? 0))
            precondition(data.entries.allSatisfy { $0.date >= june.start && $0.date < june.end })
            precondition(data.entries.map(\.date) == data.entries.map(\.date).sorted(by: >))
            if pass > 0 { runtimes.append(Double(elapsed) / 1_000_000) }
        }
        guard case let .ready(_, january, _, _) = try query(months[0], "USD", now: june.end).load(snapshot),
              case let .ready(_, bank, _, _) = try query(months[0], "INR", now: june.end).load(snapshot) else {
            preconditionFailure()
        }
        let januaryReport = try ledger.report(months[0])
        for (code, data) in [("USD", january), ("INR", bank)] {
            let total = januaryReport.invoiceTotals[code]!
            precondition(data.balanceRows(currency: code, outstanding: false).reduce(Decimal.zero) { $0 + $1.1 } == total.invoiced)
            precondition(data.balanceRows(currency: code, outstanding: true).reduce(Decimal.zero) { $0 + $1.1 } == total.outstanding)
            precondition(data.leaders.count == 3 && data.leaders.allSatisfy { $0.amount > 0 })
        }
        precondition(bank.points.last?.deposits == januaryReport.bankDeposits["INR"])
        precondition(january.points.last?.deposits == januaryReport.bankDeposits["USD"])
        precondition(january.client(snapshot.invoices[0].id) == "Example 0")
        precondition(january.state(snapshot.invoices[0]) == "Settled")
        precondition(january.state(snapshot.invoices[3]) == "Overdue")
        precondition(january.entries.filter { $0.date == months[0].start }.prefix(2).map(\.source) == [.payment(0), .payment(1)])
        let july = DateInterval(start: june.end, duration: 31 * 86400)
        guard case let .ready(future, empty, _, _) = try query(july, "USD", now: june.start).load(snapshot) else {
            preconditionFailure()
        }
        precondition(empty.entries.isEmpty && empty.latest == snapshot.payouts.map(\.depositedAt).max())
        precondition(future.previous == nil)
        return runtimes.sorted()[2]
    }
}
