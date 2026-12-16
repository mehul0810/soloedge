import Foundation
import LedgerCore
import Testing

@Test func taxDocumentsAndMatchedReceiptsSurviveEncryptedRecovery() throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: parent) }
    let location = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { parent })
    let profiles = LocalProfiles(location: location)
    let profile = try profiles.create("Sample")
    let ledger = try profiles.location(for: profile).fileURL
    let day = Date(timeIntervalSince1970: 1_735_689_600)
    var workspace = try InvoiceWorkspace(store: LedgerFileStore(fileURL: ledger))
    let client = try workspace.addCompany(name: "Fictional client")
    let project = try workspace.addProject(name: "Consulting", companyID: client.id)
    let before = try Data(contentsOf: ledger)
    #expect(try LedgerFileStore.previewBackup(before).version < 5)
    var gst = GST()
    gst.supplier = "24AAAAA0000A1Z0"
    gst.placeCode = "24"
    gst.place = "Gujarat"
    gst.rate = "18"
    gst.sac = "998314"
    let details = InvoiceDetails(seller: "Example Studio", billTo: "Gujarat", terms: "Net 30", note: "", gst: gst)
    let lines = [try InvoiceLine(description: "Development", amount: Money(1000, "INR"))]
    let draft = try workspace.writeDraft(projectID: project.id, total: Money(1180, "INR"), lines: lines,
                                         issued: day, due: day + 86400, details: details)
    _ = try workspace.issue(invoiceID: draft.id, number: "AC-0001", timeZone: .gmt)
    let credit = GSTNote(kind: .credit, number: "AC-0002", date: day, reason: "Partial credit", subtotal: try Money(100, "INR"))
    try workspace.addGSTNote(invoiceID: draft.id, note: credit)
    var business = BusinessProfile()
    business.name = "Example"
    business.series = "AC"
    #expect(business.nextNumber(in: workspace.snapshot) == "AC-0003")
    let input = Data((ProviderBatch.header + "\nEX-1,1062,12,INR,2025-01-02").utf8)
    let batch = try ProviderBatch.statement(input, provider: .razorpay, account: "Test", zone: .gmt)
    #expect(try batch.matches(in: workspace.snapshot, zone: .gmt) == [.suggested(draft.id)])
    let preview = try batch.preview(selected: [0: draft.id], in: workspace.snapshot, zone: .gmt)
    #expect(try workspace.commitPaymentImport(preview, confirmingPossibleDuplicates: false) == 1)
    let expense = try workspace.recordExpense(amount: "118", currency: "INR", date: day, memo: "Office",
                                              category: .office, cadence: nil, receipt: nil, includedGST: Money(18, "INR"))
    #expect(throws: ExpenseError.invalidTax) {
        try workspace.recordExpense(amount: "118", currency: "USD", date: day, memo: "",
                                    category: nil, cadence: nil, receipt: nil, includedGST: Money(18, "INR"))
    }
    let root = location.fileURL.deletingLastPathComponent()
    let key = Vault.generateKey()
    let preferences = try PortableSettings(zone: "Asia/Kolkata", fiscalMonth: 4).encoded()
    let copy = try Vault.backup(root: root, settings: preferences, to: parent, key: key)
    let opened = try Vault.open(copy, key: key)
    let title = try #require(opened.restore(to: root).first)
    let recovered = try profiles.location(for: .named(title)).fileURL
    let restored = try LedgerFileStore(fileURL: recovered).load()
    #expect(try batch.matches(in: restored, zone: .gmt) == [.recorded])
    #expect(restored.expenses.first?.includedGST?.amount == 18)
    #expect(restored.invoices.first?.adjustedAmount == 1062)
    #expect(try Data(contentsOf: ledger) == Data(contentsOf: recovered))
    try workspace.correct(.expense(expense), replacingWith: nil, reason: "Test reversal")
    #expect(try LedgerFileStore.previewBackup(Data(contentsOf: ledger)).version == 5)
}

@Test func reversingTaxExpenseKeepsFormatAndHistory() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LedgerFileStore(fileURL: folder.appendingPathComponent("test.json"))
    var model = try InvoiceWorkspace(store: store)
    let expense = try model.recordExpense(amount: "100", currency: "INR", date: .now, memo: "",
                                           category: nil, cadence: nil, receipt: nil, includedGST: Money(5, "INR"))
    try model.correct(.expense(expense), replacingWith: nil, reason: "Duplicate")
    #expect(try LedgerFileStore.previewBackup(Data(contentsOf: store.fileURL)).version == 5)
    #expect(try store.load().corrections.first?.original == .expense(expense))
}
