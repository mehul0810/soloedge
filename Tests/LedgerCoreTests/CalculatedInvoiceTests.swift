import Foundation
import LedgerCore
import PDFKit
import Testing

@Test func calculatedLinesRequireExactPositiveInputsAndConsistentStorage() throws {
    let rate = try Money(75, "USD")
    func hours(_ value: String) throws -> InvoiceLine {
        try InvoiceLine(description: "Consulting", quantity: value, unit: .hours, unitRate: rate)
    }
    let item = try hours("08.50")
    #expect(item.quantity == "8.5")
    #expect(item.amount.decimalText == "637.5")
    #expect(item.calculation == "8.5 hours × USD 75")
    let fixed = try InvoiceLine(description: "Setup", amount: rate)
    #expect(try InvoiceLine.total(for: [item, fixed]).decimalText == "712.5")
    for value in ["0", "-1", "", "1e3", "1,5", "1.2.3"] {
        #expect(throws: LedgerError.invalidMoney) { try hours(value) }
    }
    let huge = try Money(.greatestFiniteMagnitude, "USD")
    #expect(throws: InvoiceLineError.inexactTotal) {
        try InvoiceLine(description: "Overflow", quantity: "100", unit: .units, unitRate: huge)
    }
    let data = try JSONEncoder().encode(item)
    let stored = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for field in ["quantity", "unit", "unitRate"] {
        var partial = stored
        partial[field] = nil
        let invalid = try JSONSerialization.data(withJSONObject: partial)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(InvoiceLine.self, from: invalid) }
    }
    var changed = stored
    changed["quantity"] = "9"
    let invalid = try JSONSerialization.data(withJSONObject: changed)
    #expect(throws: InvoiceLineError.totalMismatch) { try JSONDecoder().decode(InvoiceLine.self, from: invalid) }
}

@Test func calculatedTemplateInPreviewIssuedPDFAndBackup() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("invoice.soloedge.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "Example Studio")
    let project = try workspace.addProject(name: "Example Project", companyID: company.id)
    let day = Date(timeIntervalSinceReferenceDate: 12_000)
    let line = try InvoiceLine(description: "Design", quantity: "8", unit: .hours, unitRate: Money(75, "USD"))
    for (index, template) in InvoiceTemplate.allCases.enumerated() {
        let details = InvoiceDetails(seller: "Example Services", billTo: "", terms: "Due today",
                                     note: "", template: template)
        let flat = try Invoice(id: UUID(), companyID: company.id, projectID: project.id, total: line.amount,
                               issued: day, due: day, isDraft: true, details: details)
        #expect(flat.requiresFormat6 == (template != .classic))
        let draft = try workspace.writeDraft(projectID: project.id, total: line.amount, lines: [line],
                                             issued: day, due: day, details: details)
        #expect(draft.requiresFormat6)
        let preview = try InvoicePDF.render(invoiceID: draft.id, in: workspace.snapshot, timeZone: .gmt)
        let issued = try workspace.issue(invoiceID: draft.id, number: "TEST-\(index)", timeZone: .gmt)
        let final = try InvoicePDF.renderFinal(invoiceID: issued.id, in: workspace.snapshot, timeZone: .gmt)
        for bytes in [preview, final] {
            let text = try #require(PDFDocument(data: bytes)?.string)
            #expect(text.contains("8 hours") && text.contains("USD 75") && text.contains("USD 600"))
            #expect(text.contains("Example Services"))
        }
        #expect(try InvoiceWorkspace(store: store).snapshot.invoices.last == issued)
        #expect((issued.details?.template ?? .classic) == template)
    }
    let data = try store.exportData()
    #expect(try LedgerFileStore.previewBackup(data).version == 6)
    var forged = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    forged["version"] = 5
    let invalid = try JSONSerialization.data(withJSONObject: forged)
    #expect(throws: BillingError.invalidCorrection) { try LedgerFileStore.previewBackup(invalid) }
}
