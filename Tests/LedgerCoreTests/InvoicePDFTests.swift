import Foundation
import LedgerCore
import PDFKit
import Testing

@Test func invoicePDFIsSearchablePaginatedAndReadOnly() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("fixture.soloedge.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "Fictional Company " + String(repeating: "extended name ", count: 450)
                                            + "EndOfCompany")
    let project = try workspace.addProject(name: "Fictional Project EndOfProject", companyID: company.id)
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let issuedAt = try #require(calendar.date(from: DateComponents(year: 2027, month: 4, day: 1)))
    let due = try #require(calendar.date(byAdding: .day, value: 30, to: issuedAt))
    let longLine = try InvoiceLine(description: "Detailed Review " + String(repeating: "sample description ", count: 170)
                                    + "EndOfLineDescription",
                                    amount: Money(exactText: "1234.1234567890123456789", currency: "USD"))
    let draft = try workspace.addDraft(projectID: project.id, lines: [longLine], issued: issuedAt, due: due)
    let candidate = try workspace.addDraft(projectID: project.id, amount: "5050.05",
                                           currency: "INR", issued: issuedAt, due: due)
    let issued = try workspace.markIssued(invoiceID: candidate.id)
    let before = try Data(contentsOf: store.fileURL)

    // Create both previews without selecting a destination, just as when export is canceled.
    let draftPDF = try InvoicePDF.render(invoiceID: draft.id, in: workspace.snapshot, timeZone: zone)
    let issuedPDF = try InvoicePDF.render(invoiceID: issued.id, in: workspace.snapshot, timeZone: zone)
    #expect(try Data(contentsOf: store.fileURL) == before)
    #expect(try files.contentsOfDirectory(atPath: directory.path) == ["fixture.soloedge.json"])

    let draftDocument = try #require(PDFDocument(data: draftPDF))
    let issuedDocument = try #require(PDFDocument(data: issuedPDF))
    #expect(draftDocument.pageCount > 1)
    #expect(issuedDocument.pageCount <= draftDocument.pageCount)
    let draftText = try #require(draftDocument.string)
    let issuedText = try #require(issuedDocument.string)
    #expect(draftText.contains("USD 1234.1234567890123456789"))
    #expect(draftText.contains(draft.id.uuidString))
    #expect(draftText.contains("Line 1") && draftText.contains("Detailed Review") && draftText.contains("EndOfLineDescription"))
    #expect(issuedText.contains("INR 5050.05") && issuedText.contains(issued.id.uuidString))
    #expect(issuedText.contains("2027-04-01") && issuedText.contains("2027-05-01"))
    #expect(issuedText.contains("Fictional Company") && issuedText.contains("EndOfCompany"))
    #expect(issuedText.contains("Fictional Project EndOfProject"))
    #expect(!issuedText.contains("NOT ISSUED"))
    for index in 0..<draftDocument.pageCount {
        let page = try #require(draftDocument.page(at: index))
        let text = try #require(page.string)
        #expect(text.contains("DRAFT") && text.contains("NOT ISSUED"))
        let ink = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))?.bounds(for: page))
        let media = page.bounds(for: .mediaBox)
        #expect(!ink.isEmpty && media.insetBy(dx: 35, dy: 25).contains(ink))
    }
    #expect(try #require(issuedDocument.page(at: 0)?.string).contains("RECORDED AS ISSUED"))
    #expect(throws: InvoicePDFError.invoiceNotFound) {
        try InvoicePDF.render(invoiceID: UUID(), in: workspace.snapshot, timeZone: zone)
    }
}
