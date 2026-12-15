import Foundation
import LedgerCore
import Testing

private let day = Date(timeIntervalSince1970: 0)

private func billed(_ amount: String) throws -> Invoice {
    try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                total: Money(exactText: amount, currency: "INR"), issued: day, due: day)
}

private func receipt(_ invoice: Invoice, fee: Money? = nil) throws -> ClientReceipt {
    let source = try PaymentSource(platform: "Example", account: "Demo", kind: .intermediary)
    let reference = try TransactionReference(source: source, externalID: invoice.id.uuidString)
    return try ClientReceipt(reference: reference, invoiceID: invoice.id, gross: invoice.total,
                             fee: fee, receivedAt: day)
}

@Test func lostCentCannotAuthorizePaymentOrPayoutOrPublishRoundedReport() throws {
    let large = try billed("1" + String(repeating: "0", count: 40))
    let small = try billed("0.01")
    let first = try receipt(large)
    let second = try receipt(small)
    let extra = try ClientReceipt(reference: second.reference, invoiceID: large.id,
                                  gross: small.total, receivedAt: day)
    #expect(throws: LedgerError.invalidMoney) {
        try LedgerSnapshot(invoices: [large], receipts: [first, extra])
    }
    #expect(throws: LedgerError.invalidMoney) {
        try receipt(large, fee: small.total)
    }
    let snapshot = try LedgerSnapshot(invoices: [large], receipts: [first])
    let row = "direct,Demo,Bank,extra,\(large.id),0.01,,INR,1970-01-01"
    let csv = Data((PaymentCSV.header + "\n" + row).utf8)
    let preview = try PaymentCSV.preview(csv, in: snapshot, timeZone: .gmt)
    #expect(preview.hasErrors && preview.readyCount == 0)

    let payout = try BankPayout(reference: TransactionReference(source: first.reference.source, externalID: "bundle"),
                                receiptReferences: [first.reference, second.reference],
                                bankAmount: large.total, depositedAt: day)
    #expect(throws: LedgerError.invalidMoney) {
        try LedgerSnapshot(invoices: [large, small], receipts: [first, second], payouts: [payout])
    }
    let ledger = try ReconciledLedger(invoices: [large, small], receipts: [], payouts: [])
    #expect(throws: LedgerError.invalidMoney) {
        try ledger.report(DateInterval(start: day, duration: 1))
    }
}

@Test func fullyWithheldPaymentClosesInvoiceWithoutRequiringDeposit() throws {
    let invoice = try billed("10")
    let payment = try receipt(invoice, fee: invoice.total)
    let ledger = try ReconciledLedger(invoices: [invoice], receipts: [payment], payouts: [])
    #expect(ledger.unsettledReceipts.isEmpty)
    let report = try ledger.report(DateInterval(start: day, duration: 1))
    #expect(report.invoiceTotals["INR"]?.received == 10)
    #expect(report.invoiceTotals["INR"]?.outstanding == 0)
    #expect(report.fees == ["INR": 10])
    #expect(report.pendingPayouts.isEmpty)
    #expect(report.bankDeposits.isEmpty)
}

@Test func mantissaCarryCannotReduceReportedExpenses() throws {
    let maxCoefficient = try Money(exactText: "340282366920938463463374607431768211455", currency: "INR")
    let expenses = try [Expense(money: maxCoefficient, date: day), Expense(money: Money(1, "INR"), date: day)]
    let ledger = try Ledger(invoices: [], payments: [], expenses: expenses)
    #expect(throws: LedgerError.invalidMoney) {
        try ledger.report(from: day, to: day.addingTimeInterval(1))
    }
}

@Test func ledgerOrderAndReferenceOrderKeepIntermediateSumsReproducible() throws {
    // 10^39 + 1 cannot be represented, but (1 + 9) + 10^39 can.
    let invoices = try [billed("1"), billed("9"), billed("1" + String(repeating: "0", count: 39))]
    let total = try Money(exactText: "1" + String(repeating: "0", count: 37) + "10", currency: "INR")
    let source = try PaymentSource(platform: "Example", account: "Demo", kind: .intermediary)
    let receipts = try invoices.enumerated().map { index, invoice in
        try ClientReceipt(reference: TransactionReference(source: source, externalID: String(index)),
                          invoiceID: invoice.id, gross: invoice.total, receivedAt: day)
    }
    let period = DateInterval(start: day, duration: 1)
    let pending = try ReconciledLedger(invoices: invoices, receipts: receipts + receipts, payouts: [])
    #expect(try pending.report(period).pendingPayouts["INR"] == total.amount)
    let payout = try BankPayout(reference: TransactionReference(source: source, externalID: "bundle"),
                                receiptReferences: Set(receipts.reversed().map(\.reference)),
                                bankAmount: total, depositedAt: day)
    let settled = try ReconciledLedger(invoices: invoices, receipts: receipts, payouts: [payout, payout])
    let report = try settled.report(period)
    #expect(report.invoiceTotals["INR"]?.invoiced == total.amount)
    #expect(report.bankDeposits["INR"] == total.amount)
}
