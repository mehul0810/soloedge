import Foundation
import Testing
import LedgerCore

private func date(_ day: Int) -> Date { Date(timeIntervalSince1970: Double(day * 86400)) }

@Test func separatesCashFromBilledAndCarriesPriorBalance() throws {
    let company = UUID(), project = UUID(), id = UUID()
    let usd = try Invoice(id: id, companyID: company, projectID: project, total: Money(800, "USD"), issued: date(5), due: date(12))
    let inr = try Invoice(id: UUID(), companyID: company, projectID: project, total: Money(5000, "INR"), issued: date(15), due: date(35))
    let draft = try Invoice(id: UUID(), companyID: company, projectID: UUID(), total: Money(900, "USD"), issued: date(15), due: date(35), isDraft: true)
    let ledger = try Ledger(invoices: [usd, inr, draft], payments: [
        Payment(invoiceID: id, money: Money(100, "USD"), date: date(8)),
        Payment(invoiceID: id, money: Money(200, "USD"), date: date(15)),
        Payment(invoiceID: id, money: Money(400, "USD"), date: date(30))
    ], expenses: [
        Expense(money: Money(50, "USD"), date: date(10)),
        Expense(money: Money(1000, "INR"), date: date(19))
    ])
    let rows = try ledger.report(from: date(10), to: date(30))
    #expect(rows.count == 2)
    #expect(rows["USD"]?.invoiced == 0)
    #expect(rows["USD"]?.received == 200)
    #expect(rows["USD"]?.outstanding == 500)
    #expect(rows["USD"]?.overdue == 500)
    #expect(rows["USD"]?.netCash == 150)
    #expect(rows["INR"]?.invoiced == 5000)
    #expect(rows["INR"]?.outstanding == 5000)
    #expect(rows["INR"]?.overdue == 0)
    #expect(rows["INR"]?.netCash == -1000)
    #expect(ledger.invoices(companyID: company, projectID: project).map(\.id) == [usd.id, inr.id])
}

@Test func rejectsIncompatibleOrExcessPayments() throws {
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(100, "USD"), issued: date(5), due: date(10))
    for payment in [
        try Payment(invoiceID: invoice.id, money: Money(10, "INR"), date: date(7)),
        try Payment(invoiceID: invoice.id, money: Money(110, "USD"), date: date(7)),
        try Payment(invoiceID: invoice.id, money: Money(10, "USD"), date: date(4)),
        try Payment(invoiceID: UUID(), money: Money(10, "USD"), date: date(7))
    ] {
        #expect(throws: LedgerError.invalidPayment) {
            try Ledger(invoices: [invoice], payments: [payment], expenses: [])
        }
    }
    #expect(throws: LedgerError.duplicateInvoice) {
        try Ledger(invoices: [invoice, invoice], payments: [], expenses: [])
    }
}

@Test func decimalArithmeticAndEmptyReports() throws {
    let ledger = try Ledger(invoices: [], payments: [], expenses: [
        Expense(money: Money(Decimal(string: "0.10")!, "USD"), date: date(2)),
        Expense(money: Money(Decimal(string: "0.20")!, "USD"), date: date(2))
    ])
    #expect(try ledger.report(from: date(1), to: date(4))["USD"]?.spent == Decimal(string: "0.30"))
    #expect(try ledger.report(from: date(4), to: date(5)).isEmpty)
    #expect(throws: LedgerError.invalidDates) { try ledger.report(from: date(4), to: date(4)) }
    #expect(throws: LedgerError.invalidCurrency) { try Money(1, "BAD") }
}
