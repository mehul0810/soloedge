import Foundation

@main struct BackupWorkflowSmoke {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 3, "Usage: BackupWorkflowSmoke create|reopen TEMP_DIRECTORY")
        let directory = URL(fileURLWithPath: args[2], isDirectory: true)
        let current = try LedgerFileStore(fileURL: directory.appendingPathComponent("primary.soloedge.json"))
        let target = try LedgerFileStore(fileURL: directory.appendingPathComponent("restored.soloedge.json"))
        let backup = directory.appendingPathComponent("backup.soloedge.json")
        let date = Date(timeIntervalSinceReferenceDate: 10_000)
        switch args[1] {
        case "create":
            var model = try InvoiceWorkspace(store: current)
            let company = try model.addCompany(name: "Fictional Company")
            let project = try model.addProject(name: "Fictional Project", companyID: company.id)
            let prep = try InvoiceLine(description: "Fictional preparation", amount: Money(exactText: "100.10", currency: "USD"))
            let build = try InvoiceLine(description: "Fictional implementation",
                                         amount: Money(exactText: "100.0234567890123456", currency: "USD"))
            let draft = try model.addDraft(projectID: project.id, lines: [prep, build], issued: date, due: date + 10)
            try model.markIssued(invoiceID: draft.id)
            let receipt = try model.recordPlatformPayment(invoiceID: draft.id, platform: "Fictional processor", account: "main",
                                                          reference: "receipt", gross: "20.50", fee: "0.5", receivedAt: date)
            try model.recordPlatformSettlement(source: receipt.reference.source, reference: "payout",
                                               receiptReferences: [receipt.reference], bankAmount: "1650.55",
                                               bankCurrency: "INR", depositedAt: date + 11)
            try model.recordExpense(amount: "57.25", currency: "INR", date: date)
            try model.addRetainer(projectID: project.id, amountPerTerm: "1200.60", currency: "USD",
                                  monthsPerTerm: 12, startsAt: date)
            try model.saveBackup(to: backup)
            precondition(!target.hasSavedLedger)
            print("Saved a private backup with all seven record types.")
        case "reopen":
            let original = try current.exportData()
            let copy = try Data(contentsOf: backup)
            precondition(copy == original)
            let preview = try LedgerFileStore.previewBackup(copy)
            precondition(preview.version == 1 && preview.companies == 1 && preview.projects == 1 &&
                         preview.invoices == 1 && preview.receipts == 1 && preview.payouts == 1 &&
                         preview.expenses == 1 && preview.retainers == 1)
            precondition(!target.hasSavedLedger)
            var newLedger = try InvoiceWorkspace(store: target)
            try newLedger.restoreBackup(preview)
            let reopened = try InvoiceWorkspace(store: target).snapshot
            precondition(reopened.invoices[0].total.decimalText == "200.1234567890123456")
            precondition(reopened.invoices[0].lines.map(\.description) == ["Fictional preparation", "Fictional implementation"])
            precondition(reopened.payouts[0].receiptReferences == [reopened.receipts[0].reference])
            let report = try reopened.reconciledLedger().report(DateInterval(start: date, duration: 12))
            precondition(report.closingMRR["USD"] == Decimal(string: "100.05"))
            precondition(report.cashActivity["INR"]?.net == Decimal(string: "1593.30"))
            let restored = try target.exportData()
            let untouched = try current.exportData()
            precondition(restored == original && untouched == original)
            do {
                try current.restore(preview)
                preconditionFailure("Overwrote an existing ledger")
            } catch LedgerStorageError.destinationExists {}
            print("A fresh process validated and restored exact data to a new file. Existing ledgers were not overwritten.")
        default: preconditionFailure("Expected create or reopen")
        }
    }
}
