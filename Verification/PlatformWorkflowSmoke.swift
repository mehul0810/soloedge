import Foundation

@main struct PlatformWorkflowSmoke {
    static func main() throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 3, "Usage: PlatformWorkflowSmoke create|reopen TEMP_FILE")
        let store = try LedgerFileStore(fileURL: URL(fileURLWithPath: arguments[2]))
        var model = try InvoiceWorkspace(store: store)
        let start = Date(timeIntervalSinceReferenceDate: 50)
        switch arguments[1] {
        case "create":
            let company = try model.addCompany(name: "Fictional Company")
            let project = try model.addProject(name: "Fictional Project", companyID: company.id)
            let platform = try model.addDraft(projectID: project.id, amount: "500", currency: "USD",
                                             issued: start, due: start + 100)
            let bank = try model.addDraft(projectID: project.id, amount: "800", currency: "INR",
                                         issued: start, due: start + 100)
            try model.markIssued(invoiceID: platform.id)
            try model.markIssued(invoiceID: bank.id)
            let a = try model.recordPlatformPayment(invoiceID: platform.id, platform: "Fictional Processor", account: "main",
                                                    reference: "receipt-a", gross: "100.5", fee: "2.5", receivedAt: start + 5)
            let b = try model.recordPlatformPayment(invoiceID: platform.id, platform: "Fictional Processor", account: "main",
                                                    reference: "receipt-b", gross: "200", fee: "3", receivedAt: start + 10)
            try model.recordBankPayment(invoiceID: bank.id, amount: "300.25", receivedAt: start + 10)
            let pending = try model.snapshot.reconciledLedger().report(DateInterval(start: start, duration: 15))
            precondition(pending.pendingPayouts == ["USD": 295])
            precondition(pending.bankDeposits == ["INR": Decimal(string: "300.25")!])
            try model.recordPlatformSettlement(source: a.reference.source, reference: "payout-a",
                                               receiptReferences: [a.reference, b.reference], bankAmount: "24442.55",
                                               bankCurrency: "INR", depositedAt: start + 20)
            print("Recorded two linked USD processor receipts and one independent INR payment.")
        case "reopen":
            let ledger = try model.snapshot.reconciledLedger()
            let report = try ledger.report(DateInterval(start: start, duration: 30))
            let payout = model.snapshot.payouts[0]
            precondition(payout.receiptReferences.count == 2 && payout.reference.externalID == "payout-a")
            precondition(ledger.unsettledReceipts.isEmpty && report.pendingPayouts.isEmpty)
            precondition(report.invoiceTotals["USD"]?.received == Decimal(string: "300.50"))
            precondition(report.invoiceTotals["INR"]?.received == Decimal(string: "300.25"))
            precondition(report.fees == ["USD": Decimal(string: "5.5")!])
            precondition(report.bankDeposits == ["INR": Decimal(string: "24742.80")!])
            print("Reopened the bundled cross-currency payout, exact fees and independent deposit without double counting.")
        default:
            preconditionFailure("Expected create or reopen")
        }
    }
}
