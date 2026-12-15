import Foundation
@testable import LedgerCore
import PDFKit
import Testing

@Test func onlyCompletedIssuedInvoicesProduceCustomerPDFs() throws {
    let company = try ClientCompany(name: "Example Studio")
    let project = try ClientProject(companyID: company.id, name: "Site refresh")
    let day = try #require(ISO8601DateFormatter().date(from: "2027-04-01T00:00:00+05:30"))
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    let id = UUID()
    let amount = try Money(exactText: "135.1234567890123456789", currency: "INR")
    let line = try InvoiceLine(description: "Delivery " + String(repeating: "example ", count: 900)
                               + "EndOfDelivery", amount: amount)
    let details = InvoiceDetails(seller: "Example Services\nSeller House", billTo: "Client Road",
                                 terms: "Net 30 days", note: "April work")

    func snapshot(_ details: InvoiceDetails?, draft: Bool = false, number: String? = "INV-0001") throws -> LedgerSnapshot {
        let invoice = try Invoice(id: id, companyID: company.id, projectID: project.id, total: amount,
                                  issued: day, due: day.addingTimeInterval(30 * 86400), isDraft: draft,
                                  lines: [line], details: details, number: number)
        return try LedgerSnapshot(invoices: [invoice], companies: [company], projects: [project])
    }

    let draft = try snapshot(details, draft: true, number: nil)
    let legacy = try snapshot(nil, number: nil)
    for records in [draft, legacy] {
        #expect(throws: InvoicePDFError.incompleteInvoice) {
            try InvoicePDF.renderFinal(invoiceID: id, in: records, timeZone: zone)
        }
    }
    let issued = try snapshot(details)
    let final = try InvoicePDF.renderFinal(invoiceID: id, in: issued, timeZone: zone)
    let document = try #require(PDFDocument(data: final))
    let text = try #require(document.string)
    for field in ["2027-04-01", "2027-05-01", "Example Services", "Seller House", "Example Studio",
                  "Client Road", "Site refresh", "Net 30 days", "April work", "EndOfDelivery",
                  "INR 135.1234567890123456789"] {
        #expect(text.contains(field))
    }
    #expect(!text.contains(id.uuidString) && !text.localizedCaseInsensitiveContains("preview"))
    #expect(document.pageCount > 1)
    for index in 0..<document.pageCount {
        let page = try #require(document.page(at: index))
        let pageText = try #require(page.string)
        #expect(pageText.contains("INV-0001") && pageText.contains("Page \(index + 1)"))
        let ink = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))?.bounds(for: page))
        #expect(page.bounds(for: .mediaBox).insetBy(dx: 35, dy: 25).contains(ink))
    }
    let preview = try InvoicePDF.render(invoiceID: id, in: issued, timeZone: zone)
    let previewText = try #require(PDFDocument(data: preview)?.string)
    #expect(previewText.contains("PREVIEW COPY") && previewText.contains(id.uuidString))
}
