import Foundation
import LedgerCore
import Testing

@Test func dashboardOverdueSelectionKeepsCutoffCurrencyAndDraftRules() throws {
    let today = Date(timeIntervalSince1970: 0)
    let prior = today.addingTimeInterval(-86400)
    let tomorrow = today.addingTimeInterval(86400)
    func invoice(_ due: Date, code: String = "USD", draft: Bool = false) throws -> Invoice {
        try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(100, code),
                    issued: prior, due: due, isDraft: draft)
    }
    let late = try invoice(prior), dueToday = try invoice(today)
    let source = try PaymentSource(platform: "Example", account: "Demo", kind: .directBank)
    let payments = try [today, tomorrow].enumerated().map { index, date in
        try ClientReceipt(reference: TransactionReference(source: source, externalID: String(index)),
                          invoiceID: late.id, gross: Money(50, "USD"), receivedAt: date)
    }
    let snapshot = try LedgerSnapshot(invoices: [late, dueToday, invoice(prior, code: "INR"), invoice(prior, draft: true)],
                                      receipts: payments)
    #expect(snapshot.overdueInvoices(before: today, paidThroughExclusive: tomorrow, currency: "USD") == [late])
    #expect(snapshot.overdueInvoices(before: tomorrow, paidThroughExclusive: tomorrow.addingTimeInterval(1),
                                     currency: "USD") == [dueToday])
}
