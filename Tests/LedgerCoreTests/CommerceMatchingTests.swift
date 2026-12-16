import Foundation
@testable import LedgerCore
import Testing

@Test func storeAndGatewayImportsRequireReviewAcrossLabels() throws {
    let day = Date(timeIntervalSince1970: 1_699_920_000)
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                              total: Money(200, "USD"), issued: day, due: day)
    let source = try PaymentSource(platform: "Stripe", account: "Shop", kind: .intermediary)
    let receipt = try ClientReceipt(reference: TransactionReference(source: source, externalID: "gateway_1"),
                                    invoiceID: invoice.id, gross: Money(100, "USD"), receivedAt: day)
    let snapshot = try LedgerSnapshot(invoices: [invoice], receipts: [receipt])
    let report = try MappedStatement(Data("""
    Payment ID,Date,Gross,Currency
    gateway_1,2023-11-14,100,USD
    another,2023-11-14,100,USD
    foreign,2023-11-14,100,EUR
    otherDay,2023-11-15,100,USD
    """.utf8))
    let batch = try report.batch(mapping: report.suggested, provider: .woocommerce, account: "Other", zone: .gmt)
    #expect(batch.otherSourceWarnings(in: snapshot, zone: .gmt) == [0, 1])
    #expect(try batch.matches(in: snapshot, zone: .gmt).first == .conflict)
    #expect(throws: PaymentCSVError.invalidRows) {
        try batch.preview(selected: [0: invoice.id], in: snapshot, zone: .gmt)
    }
    #expect(try batch.remainingBalances(in: snapshot, selected: [1: invoice.id])[invoice.id] == 0)
    #expect(throws: PaymentCSVError.invalidRows) {
        try batch.remainingBalances(in: snapshot, selected: [1: invoice.id, 3: invoice.id])
    }
    #expect(snapshot.receipts.count == 1)
}

@Test func commerceCSVReviewCommitAndReplay() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("test.json"))
    var model = try InvoiceWorkspace(store: store)
    let client = try model.addCompany(name: "Sample Studio")
    let project = try model.addProject(name: "Plugin", companyID: client.id)
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    let draft = try model.addDraft(projectID: project.id, amount: "80", currency: "USD", issued: day, due: day)
    try model.markIssued(invoiceID: draft.id)
    let original = try store.exportData()
    let file = try MappedStatement(Data("""
    Payment ID,Status,Gross,Fee,Currency,Date
    9001,paid,80,-2.40,USD,15/11/2023
    9002,refunded,80,-2.40,USD,15/11/2023
    """.utf8))
    var fields = file.suggested
    fields.includedStatuses = ["paid"]
    fields.negativeFees = true
    fields.dateFormat = .dmy
    let batch = try file.batch(mapping: fields, provider: .freemius, account: "Plugin", zone: .gmt)
    #expect(batch.skipped == 1)
    #expect(try batch.matches(in: model.snapshot, zone: .gmt) == [.suggested(draft.id)])
    let preview = try batch.preview(selected: [0: draft.id], in: model.snapshot, zone: .gmt)
    #expect(try store.exportData() == original)
    #expect(try model.commitPaymentImport(preview) == 1)
    let reopened = try store.load()
    #expect(reopened.receipts.first?.fee?.decimalText == "2.4")
    #expect(try batch.matches(in: reopened, zone: .gmt) == [.recorded])
    #expect(throws: PaymentCSVError.invalidRows) {
        try batch.preview(selected: [0: draft.id], in: reopened, zone: .gmt)
    }
}

@Test func genericCSVRejectsGatewayAndStorefrontReplaysInEitherOrder() throws {
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                              total: Money(200, "USD"), issued: day, due: day)
    let snapshot = try LedgerSnapshot(invoices: [invoice])
    let rows = ["Stripe", "WooCommerce"].map { platform in
        "platform,\(platform),Shop,ch_777,\(invoice.id),30,,USD,2023-11-15"
    }
    for order in [rows, Array(rows.reversed())] {
        let csv = ([PaymentCSV.header] + order).joined(separator: "\n")
        let preview = try PaymentCSV.preview(Data(csv.utf8), in: snapshot, timeZone: .gmt)
        #expect(preview.hasErrors)
        #expect(preview.readyCount == 1)
    }
}

@Test func wrongGatewaySecretsNeverReachOtherProviders() async throws {
    for provider in [PaymentProvider.stripe, .wise, .paypal, .razorpay] {
        let api = ProviderAPI(provider: provider, account: "Shop", credential: "cs_" + String(repeating: "a", count: 40))
        await #expect(throws: ProviderError.credentials) {
            try await api.fetch(from: .now.addingTimeInterval(-86400), through: .now) { _ in
                Issue.record("Misplaced credentials reached transport")
                return Data()
            }
        }
    }
}

@Test func manualAllocationsRemoveAmbiguousSuggestions() throws {
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    let invoices = try [100, 150].map { amount in
        try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(Decimal(amount), "USD"),
                    issued: day, due: day)
    }
    let snapshot = try LedgerSnapshot(invoices: invoices)
    let data = Data((ProviderBatch.header + "\na,100,,USD,2023-11-15\nb,50,,USD,2023-11-15").utf8)
    let batch = try ProviderBatch.statement(data, provider: .wise, account: "Example", zone: .gmt)
    #expect(try batch.matches(in: snapshot, zone: .gmt).first == .suggested(invoices[0].id))
    #expect(try batch.matches(in: snapshot, zone: .gmt, selected: [1: invoices[1].id]).first == .unmatched)
}
