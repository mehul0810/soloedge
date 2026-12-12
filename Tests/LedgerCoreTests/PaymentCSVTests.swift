import Foundation
import LedgerCore
import Testing

@Test func paymentCSVPreviewAndImportAreExactAtomicAndRepeatable() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("fixture.soloedge.json"))
    var model = try InvoiceWorkspace(store: store)
    let company = try model.addCompany(name: "Example")
    let project = try model.addProject(name: "Example project", companyID: company.id)
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let issued = try #require(calendar.date(from: DateComponents(year: 2027, month: 4, day: 1)))
    let end = try #require(calendar.date(byAdding: .day, value: 7, to: issued))
    func draft(_ currency: String) throws -> Invoice {
        try model.addDraft(projectID: project.id, amount: "100", currency: currency, issued: issued, due: end)
    }
    let usd = try draft("USD"), inr = try draft("INR"), unissued = try draft("INR")
    try model.markIssued(invoiceID: usd.id)
    try model.markIssued(invoiceID: inr.id)
    try model.recordBankPayment(invoiceID: inr.id, amount: "5.05", receivedAt: issued)
    func csv(_ rows: [String]) -> Data {
        Data((["\u{FEFF}" + PaymentCSV.header] + rows).joined(separator: "\r\n").utf8)
    }

    let processor = "platform,\"Example, \"\"Processor\"\"\",Main,receipt-a,\(usd.id),20.1234567890123456789,0.5,usd,2027-04-02"
    let direct = "direct,Example Bank,Main,deposit-a,\(inr.id),50.05,,INR,2027-04-02"
    let good = csv([processor, direct, processor])
    let before = try Data(contentsOf: store.fileURL)
    let preview = try PaymentCSV.preview(good, in: model.snapshot, timeZone: zone)
    #expect(preview.rows.map(\.status) == [.ready, .ready, .duplicate])
    #expect(preview.rows[0].receipt?.reference.source.platform == "Example, \"Processor\"")
    #expect(preview.rows[0].receipt?.gross.decimalText == "20.1234567890123456789")
    #expect(try Data(contentsOf: store.fileURL) == before) // Preview or cancel is read-only.

    let invalid = csv([
        processor,
        processor.replacingOccurrences(of: "20.1234567890123456789", with: "21"),
        direct.replacingOccurrences(of: "50.05", with: "99"),
        direct.replacingOccurrences(of: inr.id.uuidString, with: unissued.id.uuidString),
        direct.replacingOccurrences(of: ",INR,", with: ",USD,"),
        direct.replacingOccurrences(of: "2027-04-02", with: "2027-02-29"),
        direct.replacingOccurrences(of: "50.05,,", with: "50.05,1,"),
        "platform,missing,columns"
    ])
    let errors = try PaymentCSV.preview(invalid, in: model.snapshot, timeZone: zone)
    #expect(errors.hasErrors && errors.readyCount == 1 && errors.rows.count == 8)
    #expect(throws: PaymentCSVError.invalidRows) { try model.commitPaymentImport(errors) }
    #expect(try Data(contentsOf: store.fileURL) == before)
    #expect(throws: PaymentCSVError.invalidCSV) {
        try PaymentCSV.preview(csv(["platform,\"unterminated"]), in: model.snapshot, timeZone: zone)
    }

    // A direct payment entered after preview invalidates that preview.
    try model.recordBankPayment(invoiceID: inr.id, amount: "1", receivedAt: issued)
    let afterManual = try Data(contentsOf: store.fileURL)
    #expect(throws: PaymentCSVError.stalePreview) { try model.commitPaymentImport(preview) }
    #expect(try Data(contentsOf: store.fileURL) == afterManual)
    let current = try PaymentCSV.preview(good, in: model.snapshot, timeZone: zone)
    #expect(try model.commitPaymentImport(current) == 2)

    var reopened = try InvoiceWorkspace(store: store)
    let firstImport = try Data(contentsOf: store.fileURL)
    let duplicate = try PaymentCSV.preview(good, in: reopened.snapshot, timeZone: zone)
    #expect(duplicate.rows.map(\.status) == [.duplicate, .duplicate, .duplicate])
    #expect(try reopened.commitPaymentImport(duplicate) == 0)
    #expect(try Data(contentsOf: store.fileURL) == firstImport)
    let report = try reopened.snapshot.reconciledLedger().report(DateInterval(start: issued, end: end))
    #expect(report.invoiceTotals["USD"]?.received == Decimal(string: "20.1234567890123456789"))
    #expect(report.pendingPayouts["USD"] == Decimal(string: "19.6234567890123456789"))
    #expect(report.bankDeposits == ["INR": Decimal(string: "56.10")!])
}
