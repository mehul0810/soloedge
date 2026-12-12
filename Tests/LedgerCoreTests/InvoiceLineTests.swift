import Foundation
import LedgerCore
import Testing

@Test func exactInvoiceLinesSurviveIssuePaymentAndRestore() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("fixture.soloedge.json"))
    var model = try InvoiceWorkspace(store: store)
    let company = try model.addCompany(name: "Fictional Company")
    let project = try model.addProject(name: "Fictional Project", companyID: company.id)
    let date = Date(timeIntervalSinceReferenceDate: 10_000)
    let legacy = try model.addDraft(projectID: project.id, amount: "30.55", currency: "INR", issued: date, due: date)
    try model.markIssued(invoiceID: legacy.id)
    let original = try Data(contentsOf: store.fileURL)
    let legacyData = try store.exportData()
    let legacyJSON = try #require(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
    let invoice = try #require((legacyJSON["invoices"] as? [[String: Any]])?.first)
    #expect(invoice["lines"] == nil)
    #expect(legacyJSON["version"] as? Int == 1)
    #expect(try InvoiceWorkspace(store: store).snapshot.invoices[0].lines.isEmpty)
    #expect(try Data(contentsOf: store.fileURL) == original)

    func line(_ title: String, _ amount: String, _ currency: String = "USD") throws -> InvoiceLine {
        try InvoiceLine(description: title, amount: Money(exactText: amount, currency: currency))
    }
    let analysis = try line("  Design analysis  ", "100.10000000000000001")
    let build = try line("Implementation", "25.20000000000000002")
    let wrongCurrency = try line("Foreign currency", "1", "INR")
    let huge = try InvoiceLine(description: "Large amount", amount: Money(.greatestFiniteMagnitude, "USD"))
    let hugeSecond = try InvoiceLine(description: "Second large amount", amount: huge.amount)
    #expect(throws: InvoiceLineError.emptyDescription) { try line("  ", "1") }
    #expect(throws: InvoiceLineError.currencyMismatch) {
        try model.addDraft(projectID: project.id, lines: [analysis, wrongCurrency], issued: date, due: date)
    }
    #expect(throws: InvoiceLineError.duplicateLine) {
        try model.addDraft(projectID: project.id, lines: [analysis, analysis], issued: date, due: date)
    }
    #expect(throws: InvoiceLineError.inexactTotal) {
        try model.addDraft(projectID: project.id, lines: [huge, hugeSecond], issued: date, due: date)
    }
    #expect(try Data(contentsOf: store.fileURL) == original)

    let draft = try model.addDraft(projectID: project.id, lines: [analysis, build], issued: date, due: date)
    #expect(draft.total.decimalText == "125.30000000000000003")
    #expect(draft.lines[0].description == "Design analysis")
    let window = DateInterval(start: date, duration: 15)
    let beforeIssue = try model.snapshot.reconciledLedger().report(window)
    #expect(beforeIssue.invoiceTotals["USD"] == nil)
    let issued = try model.markIssued(invoiceID: draft.id)
    #expect(issued.id == draft.id && issued.lines == draft.lines && issued.total == draft.total)
    let receipt = try model.recordBankPayment(invoiceID: issued.id, amount: "25.20", receivedAt: date)
    let ledger = try store.exportData()
    let itemized = try LedgerFileStore.previewBackup(ledger)
    #expect(itemized.version == 2)
    let copy = try LedgerFileStore(fileURL: directory.appendingPathComponent("restored.soloedge.json"))
    try copy.restore(from: ledger)
    let reopened = try InvoiceWorkspace(store: copy).snapshot
    #expect(reopened.invoices[0].id == legacy.id && reopened.invoices[0].total.decimalText == "30.55")
    #expect(reopened.invoices[1].lines == [analysis, build])
    #expect(reopened.receipts == [receipt])
    let report = try reopened.reconciledLedger().report(window)
    #expect(report.invoiceTotals["USD"]?.invoiced == Decimal(string: "125.30000000000000003"))
    #expect(report.invoiceTotals["USD"]?.outstanding == Decimal(string: "100.10000000000000003"))

    var tampered = try #require(JSONSerialization.jsonObject(with: ledger) as? [String: Any])
    var invoices = try #require(tampered["invoices"] as? [[String: Any]])
    invoices[1]["total"] = ["amount": "100", "currency": "USD"]
    tampered["invoices"] = invoices
    #expect(throws: InvoiceLineError.totalMismatch) {
        try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: tampered))
    }
    #expect(try store.exportData() == ledger)

    // Interim build fixtures had line items in version 1. Merely loading one
    // must not mutate it. Explicit writes promote the same records to v2.
    var interim = try #require(JSONSerialization.jsonObject(with: ledger) as? [String: Any])
    interim["version"] = 1
    let interimData = try JSONSerialization.data(withJSONObject: interim, options: [.sortedKeys])
    let old = try LedgerFileStore(fileURL: directory.appendingPathComponent("interim.soloedge.json"))
    try interimData.write(to: old.fileURL)
    #expect(try LedgerFileStore.previewBackup(interimData).version == 1)
    let read = try old.readForUpdate()
    let loaded = read.snapshot
    #expect(loaded.invoices[1].lines == [analysis, build] && loaded.receipts == [receipt])
    #expect(try Data(contentsOf: old.fileURL) == interimData)
    let protectedCopy = directory.appendingPathComponent("protected.soloedge.json")
    try old.saveBackup(to: protectedCopy)
    #expect(try LedgerFileStore.previewBackup(Data(contentsOf: protectedCopy)).version == 2)
    #expect(try Data(contentsOf: old.fileURL) == interimData)
    try old.save(loaded, replacing: read.revision)
    #expect(try Data(contentsOf: old.fileURL) == ledger)
}
