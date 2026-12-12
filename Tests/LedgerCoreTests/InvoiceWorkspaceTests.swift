import Foundation
import Testing
import LedgerCore

@Suite struct InvoiceWorkspaceTests {
    private func withStore(_ block: (LedgerFileStore) throws -> Void) throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: temp, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temp) }
        try block(LedgerFileStore(fileURL: temp.appendingPathComponent("workspace.soloedge.json")))
    }

    @Test func failedEntryKeepsSavedHierarchyAndDraftAmountsExact() throws {
        try withStore { store in
            var workspace = try InvoiceWorkspace(store: store)
            #expect(workspace.snapshot.companies.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
            let company = try workspace.addCompany(name: "  Example Company  ")
            let project = try workspace.addProject(name: "Example Project", companyID: company.id)
            let original = try Data(contentsOf: store.fileURL)
            let date = Date(timeIntervalSinceReferenceDate: 100)
            #expect(throws: InvoiceWorkspaceError.invalidProject) {
                try workspace.addProject(name: "Wrong company", companyID: UUID())
            }
            for amount in ["20xyz", "1e10", "12,000.05", "0.00", "1234567890.1234567890123456789012345678901234567890"] {
                #expect(throws: LedgerError.invalidMoney) {
                    try workspace.addDraft(projectID: project.id, amount: amount, currency: "INR", issued: date, due: date)
                }
            }
            #expect(try Data(contentsOf: store.fileURL) == original)
            #expect(workspace.snapshot.invoices.isEmpty)

            let invoice = try workspace.addDraft(projectID: project.id, amount: "00012999.1234567890123456789000",
                                                 currency: "inr", issued: date, due: date)
            let reopened = try InvoiceWorkspace(store: store).snapshot
            #expect(reopened.companies[0].name == "Example Company")
            #expect(reopened.projects[0].companyID == company.id)
            #expect(reopened.invoices[0].id == invoice.id)
            #expect(reopened.invoices[0].companyID == company.id)
            #expect(reopened.invoices[0].projectID == project.id)
            #expect(reopened.invoices[0].isDraft)
            #expect(reopened.invoices[0].total.decimalText == "12999.1234567890123456789")
        }
    }

    @Test func issuanceAndPaymentRejectInvalidChangesWithoutTouchingTheFile() throws {
        try withStore { store in
            var workspace = try InvoiceWorkspace(store: store)
            let company = try workspace.addCompany(name: "Example")
            let project = try workspace.addProject(name: "Example Project", companyID: company.id)
            let date = Date(timeIntervalSinceReferenceDate: 100)
            let draft = try workspace.addDraft(projectID: project.id, amount: "100.55", currency: "INR",
                                               issued: date, due: date + 100)
            let draftData = try store.exportData()
            #expect(throws: InvoiceWorkspaceError.invoiceNotIssued) {
                try workspace.recordBankPayment(invoiceID: draft.id, amount: "1", receivedAt: date)
            }
            #expect(try store.exportData() == draftData)
            #expect(workspace.snapshot.receipts.isEmpty)
            let issued = try workspace.markIssued(invoiceID: draft.id)
            #expect(issued.id == draft.id && issued.companyID == draft.companyID && issued.projectID == draft.projectID)
            #expect(issued.issued == draft.issued && issued.due == draft.due && issued.total == draft.total)
            let part = try workspace.recordBankPayment(invoiceID: issued.id, amount: "25.05", receivedAt: date)
            let paidData = try store.exportData()
            #expect(throws: InvoiceWorkspaceError.invoiceAlreadyIssued) {
                try workspace.markIssued(invoiceID: issued.id)
            }
            #expect(throws: LedgerError.invalidPayment) {
                try workspace.recordBankPayment(invoiceID: issued.id, amount: "75.51", receivedAt: date)
            }
            #expect(throws: LedgerError.invalidPayment) {
                try workspace.recordBankPayment(invoiceID: issued.id, amount: "1", receivedAt: date - 1)
            }
            #expect(try store.exportData() == paidData)

            let loaded = try InvoiceWorkspace(store: store).snapshot
            #expect(loaded.receipts[0].reference == part.reference)
            let report = try loaded.reconciledLedger().report(DateInterval(start: date, duration: 60))
            #expect(report.invoiceTotals["INR"]?.invoiced == Decimal(string: "100.55"))
            #expect(report.invoiceTotals["INR"]?.received == Decimal(string: "25.05"))
            #expect(report.invoiceTotals["INR"]?.outstanding == Decimal(string: "75.50"))
        }
    }

    @Test func manualExpensePersistsAndCashSummaryKeepsCurrenciesAndUnsettledReceiptsSeparate() throws {
        try withStore { store in
            var workspace = try InvoiceWorkspace(store: store)
            let company = try workspace.addCompany(name: "Example")
            let project = try workspace.addProject(name: "Example Project", companyID: company.id)
            let date = Date(timeIntervalSinceReferenceDate: 100)
            let draft = try workspace.addDraft(projectID: project.id, amount: "100", currency: "INR",
                                               issued: date, due: date + 100)
            try workspace.markIssued(invoiceID: draft.id)
            try workspace.recordBankPayment(invoiceID: draft.id, amount: "25.05", receivedAt: date)
            var data = try store.exportData()
            #expect(throws: LedgerError.invalidMoney) {
                try workspace.recordExpense(amount: "-1", currency: "INR", date: date)
            }
            #expect(try store.exportData() == data)
            let expense = try workspace.recordExpense(amount: "10.02", currency: "INR", date: date, memo: "  Supplies  ")
            try workspace.recordExpense(amount: "1.20", currency: "USD", date: date)
            try workspace.recordExpense(amount: "400", currency: "INR", date: date + 60)

            // Add a processor receipt already in the model, but not in the bank.
            let snapshot = workspace.snapshot
            let platform = try PaymentSource(platform: "Example processor", account: "fixture", kind: .intermediary)
            let pending = try ClientReceipt(reference: TransactionReference(source: platform, externalID: "example"),
                                            invoiceID: draft.id, gross: Money(10, "INR"), fee: Money(1, "INR"),
                                            receivedAt: date)
            try store.save(LedgerSnapshot(invoices: snapshot.invoices, receipts: snapshot.receipts + [pending],
                                          expenses: snapshot.expenses, companies: snapshot.companies,
                                          projects: snapshot.projects), replacing: store.readForUpdate().revision)
            data = try store.exportData()

            let reopened = try InvoiceWorkspace(store: store).snapshot
            #expect(reopened.expenses[0].id == expense.id && reopened.expenses[0].memo == "Supplies")
            #expect(reopened.expenses[1].memo == nil)
            let report = try reopened.reconciledLedger().report(DateInterval(start: date, duration: 60))
            #expect(report.invoiceTotals["INR"]?.invoiced == 100)
            #expect(report.pendingPayouts["INR"] == 9)
            #expect(report.cashActivity["INR"]?.bankDeposits == Decimal(string: "25.05"))
            #expect(report.cashActivity["INR"]?.expenses == Decimal(string: "10.02"))
            #expect(report.cashActivity["INR"]?.net == Decimal(string: "15.03"))
            #expect(report.cashActivity["USD"]?.bankDeposits == 0)
            #expect(report.cashActivity["USD"]?.net == Decimal(string: "-1.20"))
            #expect(try store.exportData() == data)
        }
    }

    @Test func projectRetainersArePersistedAndOnlyAffectClosingRunRate() throws {
        try withStore { store in
            var workspace = try InvoiceWorkspace(store: store)
            let company = try workspace.addCompany(name: "Example company")
            let project = try workspace.addProject(name: "Example project", companyID: company.id)
            let start = Date(timeIntervalSinceReferenceDate: 100)
            let cutoff = start + 100
            let baseline = try store.exportData()
            #expect(throws: InvoiceWorkspaceError.invalidProject) {
                try workspace.addRetainer(projectID: UUID(), amountPerTerm: "100", currency: "INR",
                                          monthsPerTerm: 1, startsAt: start)
            }
            #expect(throws: ReconciliationError.invalidRetainer) {
                try workspace.addRetainer(projectID: project.id, amountPerTerm: "100", currency: "INR",
                                          monthsPerTerm: 1, startsAt: start, endsAt: start)
            }
            #expect(throws: ReconciliationError.invalidRetainer) {
                try workspace.addRetainer(projectID: project.id, amountPerTerm: "100", currency: "INR",
                                          monthsPerTerm: 0, startsAt: start)
            }
            #expect(try store.exportData() == baseline)
            let monthly = try workspace.addRetainer(projectID: project.id, amountPerTerm: "500.50", currency: "INR",
                                                    monthsPerTerm: 1, startsAt: start, endsAt: cutoff)
            let annual = try workspace.addRetainer(projectID: project.id, amountPerTerm: "1200.60", currency: "USD",
                                                   monthsPerTerm: 12, startsAt: cutoff)

            let reopened = try InvoiceWorkspace(store: store).snapshot
            #expect(reopened.retainers.map(\.id) == [monthly.id, annual.id])
            #expect(reopened.retainers.allSatisfy { $0.projectID == project.id })
            #expect(reopened.retainers[1].amountPerTerm.decimalText == "1200.6")
            let reconciled = try reopened.reconciledLedger()
            let prior = try reconciled.report(DateInterval(start: start - 1, end: start))
            #expect(prior.closingMRR.isEmpty)
            let first = try reconciled.report(DateInterval(start: start, end: cutoff))
            #expect(first.closingMRR == ["INR": Decimal(string: "500.50")!])
            let second = try reconciled.report(DateInterval(start: cutoff, duration: 100))
            #expect(second.closingMRR == ["USD": Decimal(string: "100.05")!])
            #expect(second.invoiceTotals.isEmpty && second.bankDeposits.isEmpty && second.cashActivity.isEmpty)
        }
    }

    @Test func existingReportingOnlySnapshotRemainsReadableAndIsNotDiscarded() throws {
        try withStore { store in
            let date = Date(timeIntervalSinceReferenceDate: 100)
            let old = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(100, "INR"),
                                  issued: date, due: date)
            try store.save(LedgerSnapshot(invoices: [old]))
            var oldSchema = try #require(JSONSerialization.jsonObject(with: store.exportData()) as? [String: Any])
            oldSchema.removeValue(forKey: "companies")
            oldSchema.removeValue(forKey: "projects")
            try JSONSerialization.data(withJSONObject: oldSchema).write(to: store.fileURL, options: .atomic)

            var workspace = try InvoiceWorkspace(store: store)
            #expect(workspace.snapshot.companies.isEmpty)
            #expect(workspace.snapshot.invoices[0].id == old.id)
            try workspace.addCompany(name: "New unrelated company")
            #expect(try store.load().invoices[0].id == old.id)
        }
    }
}
