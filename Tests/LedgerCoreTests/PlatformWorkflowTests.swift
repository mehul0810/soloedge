import Foundation
import LedgerCore
import Testing

@Test func bundledPlatformPayoutDoesNotDoubleCountInvoiceCollection() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("fixture.soloedge.json"))
    var model = try InvoiceWorkspace(store: store)
    let company = try model.addCompany(name: "Example Company")
    let project = try model.addProject(name: "Example Project", companyID: company.id)
    let start = Date(timeIntervalSinceReferenceDate: 100)
    func issued(_ amount: String, _ currency: String) throws -> Invoice {
        let draft = try model.addDraft(projectID: project.id, amount: amount, currency: currency,
                                       issued: start, due: start + 86400)
        return try model.markIssued(invoiceID: draft.id)
    }
    let i1 = try issued("400", "USD"), i2 = try issued("300", "USD"), direct = try issued("5000", "INR")
    let a = try model.recordPlatformPayment(invoiceID: i1.id, platform: " Example Processor ", account: "main",
                                            reference: "A", gross: "100.25", fee: "2.05", receivedAt: start + 5)
    let b = try model.recordPlatformPayment(invoiceID: i2.id, platform: "Example Processor", account: " main ",
                                            reference: "B", gross: "200.25", fee: "3.45", receivedAt: start + 10)
    let other = try model.recordPlatformPayment(invoiceID: i2.id, platform: "Other Processor", account: "main",
                                                reference: "A", gross: "10", receivedAt: start + 10)
    try model.recordBankPayment(invoiceID: direct.id, amount: "2500", receivedAt: start + 5)

    let baseline = try Data(contentsOf: store.fileURL)
    #expect(throws: LedgerStorageError.duplicateRecord) {
        try model.recordPlatformPayment(invoiceID: i1.id, platform: "Example Processor", account: "main",
                                        reference: " A ", gross: "100.25", fee: "2.05", receivedAt: start + 5)
    }
    #expect(throws: LedgerStorageError.duplicateRecord) {
        try model.recordPlatformPayment(invoiceID: i1.id, platform: "Example Processor", account: "main",
                                        reference: "A", gross: "100", fee: "2.05", receivedAt: start + 5)
    }
    #expect(throws: ReconciliationError.invalidFee) {
        try model.recordPlatformPayment(invoiceID: i1.id, platform: "Example Processor", account: "main",
                                        reference: "C", gross: "10", fee: "11", receivedAt: start + 5)
    }
    let source = a.reference.source
    let bundle = Set([a.reference, b.reference])
    #expect(throws: ReconciliationError.invalidPayout) {
        try model.recordPlatformSettlement(source: source, reference: "P", receiptReferences: [a.reference, other.reference],
                                           bankAmount: "24442.55", bankCurrency: "INR", depositedAt: start + 20)
    }
    #expect(throws: ReconciliationError.invalidPayout) {
        try model.recordPlatformSettlement(source: source, reference: "P", receiptReferences: bundle,
                                           bankAmount: "296", bankCurrency: "USD", depositedAt: start + 20)
    }
    #expect(throws: ReconciliationError.invalidPayout) {
        try model.recordPlatformSettlement(source: source, reference: "P", receiptReferences: bundle,
                                           bankAmount: "24442.55", bankCurrency: "INR", depositedAt: start + 9)
    }
    #expect(try Data(contentsOf: store.fileURL) == baseline)
    let payout = try model.recordPlatformSettlement(source: source, reference: "P", receiptReferences: bundle,
                                                    bankAmount: "24442.55", bankCurrency: "INR", depositedAt: start + 20)
    let settled = try Data(contentsOf: store.fileURL)
    #expect(throws: LedgerStorageError.duplicateRecord) {
        try model.recordPlatformSettlement(source: source, reference: "P", receiptReferences: bundle,
                                           bankAmount: "24442.55", bankCurrency: "INR", depositedAt: start + 20)
    }
    #expect(throws: ReconciliationError.alreadySettled) {
        try model.recordPlatformSettlement(source: source, reference: "Second", receiptReferences: bundle,
                                           bankAmount: "24442.55", bankCurrency: "INR", depositedAt: start + 20)
    }
    #expect(try Data(contentsOf: store.fileURL) == settled)
    let reopened = try InvoiceWorkspace(store: store).snapshot
    #expect(reopened.payouts == [payout])
    let ledger = try reopened.reconciledLedger()
    #expect(ledger.unsettledReceipts == [other])
    let beforePayout = try ledger.report(DateInterval(start: start, end: start + 20))
    #expect(beforePayout.bankDeposits == ["INR": 2500])
    #expect(beforePayout.pendingPayouts == ["USD": 305])
    let afterPayout = try ledger.report(DateInterval(start: start, end: start + 30))
    #expect(afterPayout.bankDeposits == ["INR": Decimal(string: "26942.55")!])
    #expect(afterPayout.fees == ["USD": Decimal(string: "5.5")!])
    #expect(afterPayout.pendingPayouts == ["USD": 10])
    #expect(afterPayout.invoiceTotals["USD"]?.received == Decimal(string: "310.50"))
    #expect(afterPayout.invoiceTotals["INR"]?.received == 2500)
}
