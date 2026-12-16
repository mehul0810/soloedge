import Foundation
@testable import LedgerCore
import PDFKit
import Testing

private let issue = Date(timeIntervalSince1970: 1_700_000_000)
private func sampleGST() -> GST {
    var gst = GST()
    gst.supplier = "24AAAAA0000A1Z0"
    gst.placeCode = "24"
    gst.place = "Gujarat"
    gst.rate = "18"
    gst.sac = "998314"
    return gst
}

private func serviceInvoice(notes: [GSTNote] = [], value: Decimal = 118, name: String = "INV-001") throws -> LedgerSnapshot {
    let company = try ClientCompany(name: "Example Studio")
    let project = try ClientProject(companyID: company.id, name: "Design")
    let line = try InvoiceLine(description: "Consulting", amount: Money(100, "INR"))
    var tax = sampleGST()
    tax.place = "=HYPERLINK()"
    let details = InvoiceDetails(seller: "Test Service", billTo: "Example, Gujarat", terms: "Net 30", note: "",
                                 gst: tax, notes: notes.isEmpty ? nil : notes)
    let invoice = try Invoice(id: UUID(), companyID: company.id, projectID: project.id,
                              total: Money(value, "INR"), issued: issue, due: issue + 10, lines: [line],
                              details: details, number: name)
    return try LedgerSnapshot(invoices: [invoice], companies: [company], projects: [project])
}

@Test func GSTComponentsAndExportValidation() throws {
    var tax = sampleGST()
    let money = try Money(50_000, "INR")
    let intrastate = try tax.calculate(money)
    #expect(intrastate.central == 4500 && intrastate.state == 4500 && intrastate.gross == 59000)
    tax.placeCode = "27"
    let interstate = try tax.calculate(money)
    #expect(interstate.integrated == 9000 && interstate.central == 0)
    tax.supplier = "04AAAAA0000A1Z0"
    tax.placeCode = "04"
    #expect(try tax.calculate(money).territory == 4500)
    tax.rate = "5"
    #expect(try tax.calculate(Money(exactText: "0.20", currency: "INR")).gross == Decimal(string: "0.22"))
    tax.rate = "18%bad"
    #expect(throws: GSTError.rate) { try tax.calculate(money) }
    tax.mode = .lut
    tax.placeCode = ""
    tax.place = "Canada"
    let item = try InvoiceLine(description: "Design", amount: Money(100, "USD"))
    #expect(throws: GSTError.lut) { try tax.validate(billTo: "Sample", lines: [item]) }
    tax.lut = "Test"
    #expect(try tax.validate(billTo: "Sample", lines: [item]) == item.amount)
    tax.mode = .export
    #expect(throws: GSTError.currency) { try tax.calculate(item.amount) }
    tax.mode = .reverse
    #expect(try tax.calculate(money).tax == 0)
    tax.mode = .exempt
    #expect(try tax.calculate(money).gross == money.amount)
}

@Test func GSTRejectsInconsistentDocumentsAndDoubleCredits() throws {
    #expect(throws: InvoiceLineError.totalMismatch) { try serviceInvoice(value: 117) }
    #expect(throws: GSTError.number) { try serviceInvoice(name: "TOO-LONG-12345678") }
    let credit = GSTNote(kind: .credit, number: "CN-1", date: issue + 100, reason: "Discount", subtotal: try Money(60, "INR"))
    #expect(throws: GSTError.adjustment) { try serviceInvoice(notes: [credit, credit]) }
    #expect(throws: BillingError.duplicateNumber) { try serviceInvoice(notes: [credit], name: "cn-1") }
}

@Test func GSTNotesAndPDFUseOriginalAndAdjustedAmounts() throws {
    let credit = GSTNote(kind: .credit, number: "CN-1", date: issue + 10, reason: "Discount", subtotal: try Money(20, "INR"), timeZone: try #require(TimeZone(identifier: "Asia/Kolkata")))
    let debit = GSTNote(kind: .debit, number: "DN-1", date: issue + 20, reason: "Additional work", subtotal: try Money(10, "INR"))
    let snapshot = try serviceInvoice(notes: [credit, debit])
    let invoice = snapshot.invoices[0]
    #expect(invoice.adjustedAmount == Decimal(string: "106.2"))
    #expect(invoice.adjustedAmount(before: credit.date) == 118)
    #expect(invoice.adjustedAmount(before: debit.date) == Decimal(string: "94.4"))
    #expect(invoice.adjustedAmount(before: debit.date + 1) == invoice.adjustedAmount)
    let ledger = try Ledger(invoices: [invoice], payments: [], expenses: [])
    let original = try ledger.report(from: issue, to: issue + 10)["INR"]
    #expect(original?.outstanding == 118)
    let adjusted = try ledger.report(from: issue + 10, to: issue + 20)["INR"]
    #expect(adjusted?.invoiced == Decimal(string: "-23.6"))
    #expect(adjusted?.outstanding == Decimal(string: "94.4"))
    let tooEarly = Payment(invoiceID: invoice.id, money: try Money(100, "INR"), date: issue + 15)
    #expect(throws: LedgerError.invalidPayment) { try Ledger(invoices: [invoice], payments: [tooEarly], expenses: []) }
    let gst = try GSTReport(snapshot: snapshot, period: DateInterval(start: issue, duration: 30))
    #expect(gst.totals["INR"]?.gross == invoice.adjustedAmount)
    #expect(String(decoding: gst.csv(timeZone: .gmt), as: UTF8.self).contains("'=HYPERLINK()"))
    let summary = String(decoding: try gst.summaryCSV(timeZone: .gmt), as: UTF8.self)
    #expect(summary.contains(",90,8.1,8.1,0,0,106.2"))
    #expect(!summary.contains("CN-1") && !summary.contains("HYPERLINK"))
    let originalPDF = try InvoicePDF.renderFinal(invoiceID: invoice.id, in: snapshot, timeZone: .gmt)
    let text = try #require(PDFDocument(data: originalPDF)?.string)
    #expect(text.contains("CGST 9%") && text.contains("SGST 9%") && text.contains("INR 118"))
    #expect(!text.contains("Discount"))
    let creditPDF = try InvoicePDF.renderNote(invoiceID: invoice.id, note: credit, in: snapshot, timeZone: .gmt)
    let note = try #require(PDFDocument(data: creditPDF)?.string)
    #expect(note.contains("CN-1") && note.contains("INV-001") && note.contains("INR 23.6"))
    #expect(!note.contains("INR 118"))
    #expect(note.contains("Credit note date   2023-11-15") || note.contains("Credit note date 2023-11-15"))
    #expect(note.contains("2023-11-14"))
}

@Test func GSTStorageIsVersionedAndValidatesNoteChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LedgerFileStore(fileURL: root.appendingPathComponent("synthetic.json"))
    let initial = try serviceInvoice()
    try store.save(initial)
    let invoice = initial.invoices[0]
    var model = try InvoiceWorkspace(store: store)
    let payment = try model.recordBankPayment(invoiceID: invoice.id, amount: "118", receivedAt: issue + 1)
    try model.correct(.receipt(payment), replacingWith: nil, reason: "Wrong account")
    let note = GSTNote(kind: .credit, number: "INV-0002", date: issue + 5, reason: "Discount", subtotal: try Money(20, "INR"), timeZone: try #require(TimeZone(identifier: "Asia/Kolkata")))
    try model.addGSTNote(invoiceID: invoice.id, note: note)
    let bytes = try Data(contentsOf: store.fileURL)
    #expect(try LedgerFileStore.previewBackup(bytes).version == 5)
    #expect(model.snapshot.nextInvoiceNumber == "INV-0003")
    #expect(try store.load().invoices[0].adjustedAmount == Decimal(string: "94.4"))
    #expect(throws: BillingError.duplicateNumber) { try model.addGSTNote(invoiceID: invoice.id, note: note) }
    #expect(try Data(contentsOf: store.fileURL) == bytes)
    var rootObject = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    for version in 1...4 {
        rootObject["version"] = version
        #expect(throws: (any Error).self) { try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: rootObject)) }
    }
}
