import Foundation

@main struct Smoke {
    static func main() throws {
        func day(_ n: Int) -> Date { Date(timeIntervalSince1970: Double(n) * 86400) }
        let client = UUID(), project = UUID(), id = UUID()
        let usd = try Invoice(id: id, companyID: client, projectID: project, total: Money(800, "USD"), issued: day(5), due: day(12))
        let inr = try Invoice(id: UUID(), companyID: client, projectID: project, total: Money(5000, "INR"), issued: day(15), due: day(35))
        let draft = try Invoice(id: UUID(), companyID: client, projectID: UUID(), total: Money(900, "USD"), issued: day(15), due: day(35), isDraft: true)
        let ledger = try Ledger(invoices: [usd, inr, draft], payments: [
            Payment(invoiceID: id, money: Money(100, "USD"), date: day(8)),
            Payment(invoiceID: id, money: Money(200, "USD"), date: day(15)),
            Payment(invoiceID: id, money: Money(400, "USD"), date: day(30))
        ], expenses: [
            Expense(money: Money(50, "USD"), date: day(10)),
            Expense(money: Money(1000, "INR"), date: day(19))
        ])
        let rows = try ledger.report(from: day(10), to: day(30))
        precondition(rows.keys.sorted() == ["INR", "USD"])
        precondition(rows["USD"]?.invoiced == 0 && rows["USD"]?.received == 200)
        precondition(rows["USD"]?.outstanding == 500 && rows["USD"]?.overdue == 500 && rows["USD"]?.netCash == 150)
        precondition(rows["INR"]?.invoiced == 5000 && rows["INR"]?.outstanding == 5000 && rows["INR"]?.overdue == 0 && rows["INR"]?.netCash == -1000)
        precondition(ledger.invoices(companyID: client, projectID: project).map(\.id) == [id, inr.id])
        do {
            _ = try Ledger(invoices: [usd], payments: [Payment(invoiceID: id, money: Money(1, "INR"), date: day(5))], expenses: [])
            preconditionFailure("Accepted a payment in the wrong currency")
        } catch LedgerError.invalidPayment {}
        do {
            _ = try Ledger(invoices: [usd], payments: [Payment(invoiceID: id, money: Money(801, "USD"), date: day(5))], expenses: [])
            preconditionFailure("Accepted an overpayment")
        } catch LedgerError.invalidPayment {}
        do {
            _ = try Ledger(invoices: [usd, usd], payments: [], expenses: [])
            preconditionFailure("Accepted a duplicate invoice")
        } catch LedgerError.duplicateInvoice {}
        let decimals = try Ledger(invoices: [], payments: [], expenses: [
            Expense(money: Money(Decimal(string: "0.10")!, "USD"), date: day(1)),
            Expense(money: Money(Decimal(string: "0.20")!, "USD"), date: day(1))
        ])
        let exact = try decimals.report(from: day(1), to: day(2))
        precondition(exact["USD"]?.spent == Decimal(string: "0.30"))
        print("Native smoke passed: client/project grouping, draft exclusion, period boundaries, partial settlement, overdue and net cash, INR/USD isolation, exact decimal addition and three invalid-input controls.")
    }
}
