import Foundation
import LedgerCore
import Testing

@Test func directoryTotalsKeepCurrencyAndDraftBoundaries() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("sample.json"))
    var model = try InvoiceWorkspace(store: store)
    let client = try model.addCompany(name: "Example", details: .init(currency: " usd ", dueDays: 14, archived: true))
    let project = try model.addProject(name: "Design", companyID: client.id,
                                      details: .init(currency: "USD", hourlyRate: "75", billingType: "Hourly"))
    let loaded = try InvoiceWorkspace(store: store).snapshot
    #expect(loaded.companies.first?.details?.currency == "USD")
    #expect(loaded.projects.first?.details?.hourlyRate == "75")
    let before = try store.exportData()
    let restored = try LedgerFileStore(fileURL: directory.appendingPathComponent("recovered.json"))
    try restored.restore(from: before)
    let reopened = try InvoiceWorkspace(store: restored).snapshot
    #expect(reopened.companies.first?.details == client.details)
    #expect(reopened.projects.first?.details == project.details)
    #expect(throws: LedgerStorageError.destinationExists) { try restored.restore(from: before) }
    #expect(try restored.exportData() == before)
    #expect(loaded.storageVersion == 8)
    #expect(try LedgerFileStore.previewBackup(before).version == 8)
    var document = try #require(JSONSerialization.jsonObject(with: before) as? [String: Any])
    document["version"] = 7
    let mislabeled = try JSONSerialization.data(withJSONObject: document)
    #expect(throws: BillingError.invalidCorrection) { try LedgerFileStore.previewBackup(mislabeled) }
    #expect(throws: InvoiceWorkspaceError.invalidProject) {
        try model.updateProjectDetails(id: project.id, details: .init(currency: "USD", hourlyRate: "-1"))
    }
    #expect(try store.exportData() == before)
    let date = Date(timeIntervalSinceReferenceDate: 823_200_000)
    func invoice(_ currency: String, draft: Bool = false) throws -> Invoice {
        try Invoice(id: UUID(), companyID: client.id, projectID: project.id, total: Money(100, currency),
                    issued: date, due: date + 86400, isDraft: draft)
    }
    let usd = try invoice("USD")
    let source = try PaymentSource(platform: "Example", account: "A", kind: .directBank)
    let receipt = try ClientReceipt(reference: TransactionReference(source: source, externalID: "A"),
                                    invoiceID: usd.id, gross: Money(40, "USD"), receivedAt: date)
    let expense = try Expense(money: Money(15, "USD"), date: date, projectID: project.id)
    let snapshot = try LedgerSnapshot(invoices: [usd, invoice("INR"), invoice("USD", draft: true)],
                                      receipts: [receipt], expenses: [expense], companies: [client], projects: [project])
    for clients in [true, false] {
        let result = try DirectorySummary(snapshot: snapshot, clients: clients)
        let key = clients ? client.id : project.id
        #expect(result.invoices[key]?.count == 3)
        #expect(result.totals[key]?["USD"]?.billed == 100)
        #expect(result.totals[key]?["USD"]?.outstanding == 60)
        #expect(result.totals[key]?["USD"]?.billedLessExpenses == 85)
        #expect(result.totals[key]?["INR"]?.outstanding == 100)
    }
}
