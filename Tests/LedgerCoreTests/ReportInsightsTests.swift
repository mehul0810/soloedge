import Foundation
@testable import LedgerCore
import Testing

@Test func agingCountsAccountingDaysAndUnpaidBalancesAtClose() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let cal = AccountingCalendar.calendar(in: zone)
    let end = try #require(cal.date(from: DateComponents(year: 2028, month: 4, day: 1)))
    func before(_ days: Int) -> Date { cal.date(byAdding: .day, value: -days, to: end)! }
    let company = UUID(), project = UUID()
    let invoices = try [1, 30, 31, 60, 61, 90, 91, 0].map { days in
        try Invoice(id: UUID(), companyID: company, projectID: project, total: Money(100, "USD"),
                    issued: before(140), due: before(days).addingTimeInterval(3600 * 15))
    }
    let source = try PaymentSource(platform: "Test", account: "Test", kind: .directBank)
    let payments = try [1, 0].map { days in
        try ClientReceipt(reference: TransactionReference(source: source, externalID: String(days)),
                          invoiceID: invoices[0].id, gross: Money(25, "USD"), receivedAt: before(days))
    }
    let snapshot = try LedgerSnapshot(invoices: invoices, receipts: payments)
    let data = try #require(snapshot.insights(period: .year, containing: before(1), timeZone: zone)["USD"])
    #expect(data.balances == [.first: 175, .second: 200, .third: 200, .oldest: 100])
    #expect(data.clients.first?.outstanding == 775)
    #expect(data.clients.first?.collected == 25)
    #expect(data.months.last?.collected == 25)
    let summary = try snapshot.reconciledLedger().report(ReportPeriod.year.interval(containing: before(1), in: zone))
    #expect(data.balances.values.reduce(0, +) == summary.invoiceTotals["USD"]?.overdue)
}

@Test func insightsSeparateClientIdentityGrossPaymentsAndBankCash() throws {
    let a = try ClientCompany(name: "Example"), b = try ClientCompany(name: "Example")
    let x = try ClientProject(companyID: a.id, name: "First"), y = try ClientProject(companyID: b.id, name: "Second")
    let start = Date(timeIntervalSince1970: 0)
    func invoice(_ project: ClientProject, _ date: Date, draft: Bool = false) throws -> Invoice {
        try Invoice(id: UUID(), companyID: project.companyID, projectID: project.id, total: Money(100, "USD"),
                    issued: date, due: date, isDraft: draft)
    }
    let old = try invoice(x, start.addingTimeInterval(-1))
    let source = try PaymentSource(platform: "Test", account: "Demo", kind: .intermediary)
    let receipt = try ClientReceipt(reference: TransactionReference(source: source, externalID: "R"),
                                    invoiceID: old.id, gross: Money(100, "USD"), fee: Money(5, "USD"), receivedAt: start)
    let payout = try BankPayout(reference: TransactionReference(source: source, externalID: "P"),
                                receiptReferences: [receipt.reference], bankAmount: Money(8000, "INR"), depositedAt: start)
    let snapshot = try LedgerSnapshot(invoices: [old, invoice(y, start), invoice(x, start, draft: true)],
                                      receipts: [receipt], payouts: [payout],
                                      expenses: [Expense(money: Money(50, "INR"), date: start)],
                                      companies: [a, b], projects: [x, y])
    let rows = try snapshot.insights(period: .month, containing: start, timeZone: .gmt)
    let clients = try #require(rows["USD"]?.clients)
    #expect(clients.map(\.id) == [a.id, b.id])
    #expect(clients[0].billed == 0 && clients[0].collected == 100)
    #expect(clients[1].billed == 100 && clients[1].outstanding == 100)
    #expect(rows["USD"]?.months.count == 12)
    #expect(rows["USD"]?.months[10].billed == 100)
    #expect(rows["USD"]?.months.last?.deposits == 0)
    #expect(rows["INR"]?.months.last?.net == 7950)
    #expect(rows["INR"]?.clients.isEmpty == true)
}

@Test func skippedMidnightDoesNotShiftAdjacentReportingMonths() throws {
    let zone = try #require(TimeZone(identifier: "America/Havana"))
    let cal = AccountingCalendar.calendar(in: zone)
    func day(_ month: Int) -> Date {
        cal.date(from: DateComponents(year: 2012, month: month, day: 1))!
    }
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(10, "USD"),
                              issued: day(3), due: day(4))
    let snapshot = try LedgerSnapshot(invoices: [invoice], expenses: [Expense(money: Money(5, "USD"), date: day(5))])
    let april = try ReportPeriod.month.interval(containing: day(4), in: zone)
    #expect(april.end == day(5))
    let rows = try #require(snapshot.insights(period: .month, containing: day(4), timeZone: zone)["USD"])
    #expect(rows.months[10].billed == 10)
    #expect(rows.months[11].expenses == 0)
    #expect(rows.overdue[.first]?.first?.days == 30)
}
