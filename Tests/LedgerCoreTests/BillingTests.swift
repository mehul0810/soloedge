import Foundation
import LedgerCore
import PDFKit
import Testing

private let day = Date(timeIntervalSince1970: 0)
private let details = InvoiceDetails(seller: "Example Studio", billTo: "Delivery Street", terms: "Net 30", note: "Design")
private let period = DateInterval(start: day, duration: 86400)

private func withLedger(_ test: (inout InvoiceWorkspace, LedgerFileStore, Invoice) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LedgerFileStore(fileURL: dir.appendingPathComponent("example.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "Example")
    let project = try workspace.addProject(name: "Demo", companyID: company.id)
    let draft = try workspace.addDraft(projectID: project.id, amount: "100", currency: "USD", issued: day, due: day)
    let first = try Data(contentsOf: store.fileURL)
    #expect(try LedgerFileStore.previewBackup(first).version == 1)
    #expect(throws: BillingError.incompleteInvoice) { try workspace.issue(invoiceID: draft.id, number: "INV-0001") }
    #expect(try Data(contentsOf: store.fileURL) == first)
    let edited = try workspace.writeDraft(projectID: project.id, editing: draft.id, total: Money(120, "USD"),
                                          lines: [], issued: day, due: day.addingTimeInterval(30 * 86400), details: details)
    #expect(edited.id == draft.id)
    #expect(try store.load().invoices == [edited])
    let invoice = try workspace.issue(invoiceID: draft.id, number: workspace.snapshot.nextInvoiceNumber, timeZone: .gmt)
    #expect(invoice.number == "INV-0001")
    try test(&workspace, store, invoice)
}

@Test func issueEditCopyAndVoidKeepNumbersAndDatesStable() throws {
    try withLedger { workspace, store, invoice in
        let data = try InvoicePDF.renderFinal(invoiceID: invoice.id, in: store.load(),
                                             timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        #expect(PDFDocument(data: data)?.string?.contains("1970-01-01") == true)
        #expect(throws: InvoiceWorkspaceError.invoiceAlreadyIssued) {
            try workspace.writeDraft(projectID: invoice.projectID, editing: invoice.id, total: invoice.total,
                                     lines: [], issued: day, due: day, details: details)
        }
        let line = try InvoiceLine(description: "Work", amount: invoice.total)
        let copy = try workspace.writeDraft(projectID: invoice.projectID, total: invoice.total, lines: [line],
                                            issued: day, due: invoice.due, details: details)
        #expect(copy.id != invoice.id && copy.isDraft && copy.number == nil)
        #expect(throws: BillingError.duplicateNumber) { try workspace.issue(invoiceID: copy.id, number: "inv-0001") }
        #expect(throws: BillingError.invalidNumber) { try workspace.issue(invoiceID: copy.id, number: "../test") }
        let replacement = try Invoice(id: UUID(), companyID: invoice.companyID, projectID: invoice.projectID,
                                      total: invoice.total, issued: day, due: invoice.due, isDraft: true, details: details)
        let stale = workspace
        try stale.requireActiveInvoice(invoice)
        try workspace.correct(.invoice(invoice), replacingWith: .invoice(replacement), reason: "Wrong terms")
        #expect(throws: LedgerStorageError.staleWorkspace) { try stale.requireActiveInvoice(invoice) }
        #expect(workspace.snapshot.nextInvoiceNumber == "INV-0002")
        #expect(throws: BillingError.duplicateNumber) { try workspace.issue(invoiceID: copy.id, number: "INV-0001") }
        let revised = try workspace.issue(invoiceID: replacement.id, number: "FY/2027-02")
        try workspace.correct(.invoice(copy), replacingWith: nil, reason: "Unused draft")
        let reopened = try store.load()
        #expect(reopened.invoices == [revised] && reopened.corrections.count == 2)
        #expect(try reopened.reconciledLedger().report(period).invoiceTotals["USD"]?.invoiced == 120)
        let backup = store.fileURL.appendingPathExtension("backup")
        try workspace.saveBackup(to: backup)
        let bytes = try Data(contentsOf: backup)
        let preview = try LedgerFileStore.previewBackup(bytes)
        #expect(preview.version == 3 && preview.corrections == 2)
        let restored = try LedgerFileStore(fileURL: store.fileURL.appendingPathExtension("restore"))
        try restored.restore(preview)
        #expect(try restored.exportData() == bytes)
        var doc = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        doc["version"] = 2
        #expect(throws: BillingError.invalidCorrection) {
            try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: doc))
        }
    }
}

@Test func correctedAndReversedPaymentsStayOutOfCSVReplay() throws {
    try withLedger { workspace, store, invoice in
        let receipt = try workspace.recordBankPayment(invoiceID: invoice.id, amount: "50", receivedAt: day, reference: "r1")
        let before = try Data(contentsOf: store.fileURL)
        #expect(throws: BillingError.paymentAttached) {
            try workspace.correct(.invoice(invoice), replacingWith: nil, reason: "Wrong company")
        }
        let excess = try ClientReceipt(reference: receipt.reference, invoiceID: invoice.id,
                                       gross: Money(130, "USD"), receivedAt: day)
        #expect(throws: LedgerError.invalidPayment) {
            try workspace.correct(.receipt(receipt), replacingWith: .receipt(excess), reason: "Overpaid")
        }
        #expect(try Data(contentsOf: store.fileURL) == before)
        let corrected = try ClientReceipt(reference: receipt.reference, invoiceID: invoice.id,
                                          gross: Money(45, "USD"), receivedAt: day)
        try workspace.correct(.receipt(receipt), replacingWith: .receipt(corrected), reason: "Bank statement")
        #expect(try store.load().reconciledLedger().report(period).invoiceTotals["USD"]?.outstanding == 75)
        try workspace.correct(.receipt(corrected), replacingWith: nil, reason: "Duplicate")
        let csv = Data((PaymentCSV.header + "\ndirect,Manual bank payment,Local entry,r1,\(invoice.id),50,,USD,1970-01-01").utf8)
        #expect(try PaymentCSV.preview(csv, in: store.load(), timeZone: .gmt).hasErrors)
        #expect(throws: BillingError.reversedReference) {
            try workspace.recordBankPayment(invoiceID: invoice.id, amount: "50", receivedAt: day, reference: "r1")
        }
        try workspace.correct(.invoice(invoice), replacingWith: nil, reason: "Cancelled")
        #expect(try store.load().reconciledLedger().report(period).currencies.isEmpty)
    }
}

@Test func payoutCorrectionEnforcesDependenciesAndValidatesHistory() throws {
    try withLedger { workspace, store, invoice in
        let payment = try workspace.recordPlatformPayment(invoiceID: invoice.id, platform: "Demo", account: "A",
                                                          reference: "P", gross: "50", fee: "2", receivedAt: day)
        let payout = try workspace.recordPlatformSettlement(source: payment.reference.source, reference: "B",
            receiptReferences: [payment.reference], bankAmount: "48", bankCurrency: "USD", depositedAt: day)
        #expect(throws: BillingError.settledPayment) {
            try workspace.correct(.receipt(payment), replacingWith: nil, reason: "Wrong amount")
        }
        let fixed = BankPayout(reference: payout.reference, receiptReferences: payout.receiptReferences,
                               bankAmount: payout.bankAmount, depositedAt: day.addingTimeInterval(86400))
        try workspace.correct(.payout(payout), replacingWith: .payout(fixed), reason: "Posted tomorrow")
        #expect(try store.load().reconciledLedger().report(period).pendingPayouts["USD"] == 48)
        try workspace.correct(.payout(fixed), replacingWith: nil, reason: "Mismatched deposit")
        #expect(try store.load().reconciledLedger().unsettledReceipts == [payment])
        let bytes = try store.exportData()
        let bad = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: #""amount":"48""#, with: #""amount":"47""#)
        #expect(throws: ReconciliationError.invalidPayout) { try LedgerFileStore.previewBackup(Data(bad.utf8)) }
        let changed = try ClientReceipt(reference: payment.reference, invoiceID: invoice.id,
                                        gross: payment.gross, fee: Money(5, "USD"), receivedAt: day)
        try workspace.correct(.receipt(payment), replacingWith: .receipt(changed), reason: "Fee")
        try workspace.recordPlatformSettlement(source: payment.reference.source, reference: "B2",
            receiptReferences: [payment.reference], bankAmount: "45", bankCurrency: "USD", depositedAt: day)
        #expect(try store.load().reconciledLedger().report(period).bankDeposits["USD"] == 45)
    }
}

@Test func expenseAndRetainerCorrectionsRejectStaleAndEmptyChanges() throws {
    try withLedger { workspace, store, invoice in
        let original = try workspace.recordExpense(amount: "25", currency: "USD", date: day)
        var stale = workspace
        let revised = try Expense(id: original.id, money: Money(10, "USD"), date: day, memo: "Travel")
        #expect(throws: BillingError.missingReason) {
            try workspace.correct(.expense(original), replacingWith: nil, reason: "  ")
        }
        try workspace.correct(.expense(original), replacingWith: .expense(revised), reason: "Typo")
        #expect(throws: LedgerStorageError.staleWorkspace) {
            try stale.correct(.expense(original), replacingWith: nil, reason: "Old")
        }
        #expect(stale.snapshot.expenses == [original])
        let r = try workspace.addRetainer(projectID: invoice.projectID, amountPerTerm: "90", currency: "USD",
                                          monthsPerTerm: 1, startsAt: day)
        let quarterly = try Retainer(id: r.id, amountPerTerm: r.amountPerTerm, monthsPerTerm: 3, startsAt: day,
                                     projectID: invoice.projectID)
        try workspace.correct(.retainer(r), replacingWith: .retainer(quarterly), reason: "Quarterly")
        let report = try store.load().reconciledLedger().report(period)
        #expect(report.closingMRR["USD"] == 30 && report.cashActivity["USD"]?.net == -10)
        try workspace.correct(.retainer(quarterly), replacingWith: nil, reason: "Cancelled")
        try workspace.correct(.expense(revised), replacingWith: nil, reason: "Reimbursed")
        let reopened = try store.load()
        #expect(reopened.corrections.count == 4 && reopened.expenses.isEmpty && reopened.retainers.isEmpty)
    }
}
