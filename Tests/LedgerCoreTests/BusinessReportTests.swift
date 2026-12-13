import Foundation
import LedgerCore
import Testing

@Test func fiscalWindowsKeepCurrencyCashAndClosingRunRatesDistinct() throws {
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    let parser = ISO8601DateFormatter()
    func day(_ text: String) throws -> Date {
        try #require(parser.date(from: text + "T00:00:00+05:30"))
    }
    let january = try day("2027-01-01")
    let marchEnd = try day("2027-03-31")
    let april = try day("2027-04-01")
    let may = try day("2027-05-01")
    let july = try day("2027-07-01")
    let followingApril = try day("2028-04-01")
    let company = UUID(), project = UUID()
    func invoice(_ amount: Decimal, currency: String, issue: Date) throws -> Invoice {
        try Invoice(id: UUID(), companyID: company, projectID: project,
                    total: Money(amount, currency), issued: issue, due: issue)
    }
    let oneOff = try invoice(100, currency: "INR", issue: marchEnd)
    let dollar = try invoice(50, currency: "USD", issue: april)
    let later = try invoice(30, currency: "INR", issue: july)
    let bank = try PaymentSource(platform: "Example bank", account: "fixture", kind: .directBank)
    let platform = try PaymentSource(platform: "Example platform", account: "fixture", kind: .intermediary)
    let direct = try ClientReceipt(reference: TransactionReference(source: bank, externalID: "same-id"),
                                   invoiceID: oneOff.id, gross: Money(20, "INR"), receivedAt: april)
    let pending = try ClientReceipt(reference: TransactionReference(source: platform, externalID: "same-id"),
                                    invoiceID: dollar.id, gross: Money(10, "USD"), fee: Money(1, "USD"),
                                    receivedAt: may)
    let gbp = try Retainer(id: UUID(), amountPerTerm: Money(120, "GBP"), monthsPerTerm: 12,
                           startsAt: january, endsAt: july)
    let cad = try Retainer(id: UUID(), amountPerTerm: Money(60, "CAD"), monthsPerTerm: 3, startsAt: july)
    let expense = try Expense(money: Money(Decimal(string: "0.10")!, "INR"), date: april)
    let nextMonthExpense = try Expense(money: Money(Decimal(string: "0.20")!, "INR"), date: may)
    let model = try ReconciledLedger(invoices: [oneOff, dollar, later], receipts: [direct, direct, pending],
                                    payouts: [], expenses: [expense, nextMonthExpense], retainers: [gbp, cad])

    let prior = try ReportPeriod.year.interval(containing: marchEnd, in: zone)
    let month = try ReportPeriod.month.interval(containing: april, in: zone)
    let quarter = try ReportPeriod.quarter.interval(containing: may, in: zone)
    let year = try ReportPeriod.year.interval(containing: april, in: zone)
    let calendar = try ReportPeriod.year.interval(containing: april, in: zone, fiscalYearStartMonth: 1)
    #expect(prior.end == month.start && month.end == may)
    #expect(quarter.start == april && quarter.end == july)
    #expect(year.start == april && year.end == followingApril)
    #expect(calendar.start == january && calendar.end != year.end)

    let priorReport = try model.report(prior)
    #expect(priorReport.invoiceTotals["INR"]?.invoiced == 100)
    #expect(priorReport.cashActivity.isEmpty)
    let aprilReport = try model.report(month)
    #expect(aprilReport.invoiceTotals["INR"]?.invoiced == 0)
    #expect(aprilReport.invoiceTotals["INR"]?.received == 20)
    #expect(aprilReport.invoiceTotals["USD"]?.received == 0)
    #expect(aprilReport.cashActivity["INR"]?.net == Decimal(string: "19.90"))
    #expect(aprilReport.currencies == ["GBP", "INR", "USD"])

    let quarterReport = try model.report(quarter)
    #expect(quarterReport.invoiceTotals["INR"]?.invoiced == 0) // July is excluded.
    #expect(quarterReport.invoiceTotals["USD"]?.received == 10)
    #expect(quarterReport.pendingPayouts["USD"] == 9)
    #expect(quarterReport.cashActivity["USD"] == nil) // Collected does not mean deposited.
    #expect(quarterReport.cashActivity["INR"]?.net == Decimal(string: "19.70"))
    #expect(quarterReport.closingMRR == ["GBP": 10]) // Status just before July starts.

    let fiscalReport = try model.report(year)
    #expect(fiscalReport.invoiceTotals["INR"]?.invoiced == 30)
    #expect(fiscalReport.closingMRR == ["CAD": 20]) // Not 20 times several months.
    let calendarReport = try model.report(calendar)
    #expect(calendarReport.invoiceTotals["INR"]?.invoiced == 130)
    #expect(calendarReport.closingMRR == ["CAD": 20])
}

@Test func twoCompletedFiscalYearsReportSeparateClosingRunRates() throws {
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    func day(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day)))
    }

    let firstStart = try day(2026, 4, 1)
    let renewal = try day(2027, 4, 1)
    let retainers = try [
        Retainer(id: UUID(), amountPerTerm: Money(100, "USD"), monthsPerTerm: 1,
                 startsAt: firstStart, endsAt: renewal),
        Retainer(id: UUID(), amountPerTerm: Money(125, "USD"), monthsPerTerm: 1, startsAt: renewal),
        Retainer(id: UUID(), amountPerTerm: Money(5000, "INR"), monthsPerTerm: 1, startsAt: firstStart),
    ]
    let ledger = try ReconciledLedger(invoices: [], receipts: [], payouts: [], expenses: [], retainers: retainers)
    let prior = try ReportPeriod.year.interval(containing: day(2027, 3, 31), in: zone)
    let current = try ReportPeriod.year.interval(containing: day(2028, 3, 31), in: zone)
    #expect(prior.end == renewal && current.start == renewal)
    #expect(try ledger.report(prior).closingMRR == ["USD": 100, "INR": 5000])
    #expect(try ledger.report(current).closingMRR == ["USD": 125, "INR": 5000])
}
