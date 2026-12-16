import Foundation
@testable import LedgerCore
import Testing

private let providerDate = Date(timeIntervalSince1970: 1_700_000_000)

@Test func providerReportRequestsAreReadOnlyAndRejectIncompleteReports() async throws {
    let start = providerDate.addingTimeInterval(-3600)
    let api = ProviderAPI(provider: .stripe, account: "Main", credential: "rk_live_fixture")
    let batch = try await api.fetch(from: start, through: providerDate) { request in
        #expect(request.httpMethod == "GET")
        #expect(request.url?.host == "api.stripe.com")
        #expect(request.url?.path == "/v1/balance_transactions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer rk_live_fixture")
        #expect(request.url?.absoluteString.contains("fixture") == false)
        #expect(request.httpBody == nil)
        return Data("""
        {"has_more":false,"data":[
         {"id":"txn_A","type":"charge","currency":"usd","status":"available","amount":10025,"fee":95,"created":1700000000},
         {"id":"txn_B","type":"refund","currency":"usd","status":"available","amount":-10025,"fee":0,"created":1700000000},
         {"id":"txn_C","type":"charge","currency":"usd","status":"pending","amount":9000,"fee":90,"created":1700000000},
         {"id":"txn_D","type":"charge","currency":"usd","status":"available","amount":999,"fee":90,"exchange_rate":1.2,"created":1700000000}
        ]}
        """.utf8)
    }
    #expect(batch.skipped == 3)
    #expect(batch.payments.first?.gross.decimalText == "100.25")
    #expect(batch.payments.first?.fee?.decimalText == "0.95")
    #expect(throws: ProviderError.tooMany) { try api.decode(Data(#"{"has_more":true,"data":[]}"#.utf8)) }
    #expect(throws: ProviderError.credentials) {
        try ProviderAPI(provider: .stripe, account: "Main", credential: "sk_live_unrestricted")
            .request(from: start, through: providerDate)
    }
    #expect(throws: ProviderError.unsupported) {
        try api.request(from: providerDate, through: start)
    }
}

@Test func providerPayPalScopesIDsByPaymentEventAndRejectsPagination() throws {
    let api = ProviderAPI(provider: .paypal, account: "Main", credential: "fixture")
    let request = try api.request(from: providerDate.addingTimeInterval(-100), through: providerDate)
    #expect(request.url?.host == "api-m.paypal.com")
    #expect(request.url?.path == "/v1/reporting/transactions")
    let batch = try api.decode(Data("""
    {"total_items":2,"transaction_details":[
      {"transaction_info":{"transaction_id":"xyz","transaction_event_code":"T0006","transaction_initiation_date":"2023-11-14T22:13:20Z","transaction_status":"S","transaction_amount":{"currency_code":"USD","value":"100.25"},"fee_amount":{"currency_code":"USD","value":"-1.23"}}},
      {"transaction_info":{"transaction_id":"xyz","transaction_event_code":"T1107","transaction_initiation_date":"2023-11-14T22:13:20Z","transaction_status":"S","transaction_amount":{"currency_code":"USD","value":"100.25"}}}
    ]}
    """.utf8))
    #expect(batch.skipped == 1)
    #expect(batch.payments.map(\.reference) == ["xyz:T0006"])
    #expect(batch.payments.first?.fee?.decimalText == "1.23")
    #expect(throws: ProviderError.tooMany) { try api.decode(Data(#"{"total_items":11,"transaction_details":[]}"#.utf8)) }
}

@Test func providerWiseValidatesIDsAndRestrictsStatementsToUnambiguousCredits() throws {
    let api = ProviderAPI(provider: .wise, account: "Main", credential: "fixture", identifier: "123", balance: "456", currency: "USD")
    let start = providerDate.addingTimeInterval(-100)
    let request = try api.request(from: start, through: providerDate)
    #expect(request.url?.host == "api.wise.com")
    #expect(request.url?.path.hasSuffix("/profiles/123/balance-statements/456/statement.json") == true)
    #expect(throws: ProviderError.credentials) {
        try ProviderAPI(provider: .wise, account: "Main", credential: "fixture", identifier: "../abc", balance: "456", currency: "USD")
            .request(from: start, through: providerDate)
    }
    let batch = try api.decode(Data("""
    {"transactions":[
      {"type":"CREDIT","date":"2023-11-14T22:13:20.000Z","referenceNumber":"abc","details":{"type":"DEPOSIT","senderName":"Example"},"amount":{"value":99.07,"currency":"USD"},"totalFees":{"value":0,"currency":"USD"}},
      {"type":"CREDIT","date":"2023-11-14T22:13:20.000Z","referenceNumber":"xyz","details":{"type":"DEPOSIT","senderName":"Example"},"amount":{"value":12,"currency":"USD"},"totalFees":{"value":1,"currency":"USD"}}
    ]}
    """.utf8))
    #expect(batch.skipped == 1)
    #expect(batch.payments.first?.gross.decimalText == "99.07")
}

@Test func providerRazorpayOnlyImportsCapturedDomesticPaymentsWithKnownFees() throws {
    let api = ProviderAPI(provider: .razorpay, account: "Main", credential: "fixture", identifier: "rzp_live_fixture")
    let request = try api.request(from: providerDate.addingTimeInterval(-100), through: providerDate)
    #expect(request.url?.host == "api.razorpay.com")
    #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
    let batch = try api.decode(Data("""
    {"items":[
      {"id":"pay_1","status":"captured","currency":"INR","amount":10000,"created_at":1700000000,"amount_refunded":0,"fee":220,"international":false},
      {"id":"pay_2","status":"authorized","currency":"INR","amount":10000,"created_at":1700000000,"amount_refunded":0,"fee":null,"international":false},
      {"id":"pay_3","status":"captured","currency":"INR","amount":10000,"created_at":1700000000,"amount_refunded":550,"fee":220,"international":false}
    ]}
    """.utf8))
    #expect(batch.skipped == 2)
    #expect(batch.payments.first?.gross.decimalText == "100")
    #expect(batch.payments.first?.fee?.decimalText == "2.2")
}

@Test func providerStatementReviewsAreIsolatedAndNeverDoublePost() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LedgerFileStore(fileURL: dir.appendingPathComponent("example.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "Fictional")
    let project = try workspace.addProject(name: "Example", companyID: company.id)
    let draft = try workspace.addDraft(projectID: project.id, amount: "105", currency: "USD", issued: providerDate, due: providerDate)
    try workspace.markIssued(invoiceID: draft.id)
    try workspace.recordBankPayment(invoiceID: draft.id, amount: "5", receivedAt: providerDate)
    let old = try Data(contentsOf: store.fileURL)
    func statement(_ rows: String) throws -> ProviderBatch {
        try ProviderBatch.statement(Data((ProviderBatch.header + "\n" + rows).utf8), provider: .wise, account: "Main", zone: .gmt)
    }
    let payment = try statement("\"A,1\",100,1.25,USD,2023-11-15")
    #expect(try payment.matches(in: workspace.snapshot, zone: .gmt) == [.suggested(draft.id)])
    let plan = try payment.preview(selected: [0: draft.id], in: workspace.snapshot, zone: .gmt)
    #expect(plan.readyCount == 1)
    #expect(try Data(contentsOf: store.fileURL) == old)
    #expect(try workspace.commitPaymentImport(plan) == 1)
    #expect(try payment.matches(in: workspace.snapshot, zone: .gmt) == [.recorded])
    #expect(throws: PaymentCSVError.invalidRows) {
        try payment.preview(selected: [0: draft.id], in: workspace.snapshot, zone: .gmt)
    }
    let duplicate = try statement("b,1,,USD,2023-11-15\nb,2,,USD,2023-11-15")
    #expect(try duplicate.matches(in: workspace.snapshot, zone: .gmt) == [.conflict, .conflict])
    let over = try statement("c,1,,USD,2023-11-15")
    #expect(try over.preview(selected: [0: draft.id], in: workspace.snapshot, zone: .gmt).hasErrors)
}

@Test func providerBackupSettingsAreLimitedToLabels() throws {
    try ProviderSettings.validate(Data(#"{"Stripe":"Business","PayPal":"Main 2"}"#.utf8))
    for text in [#"{"Endpoint":"Unknown"}"#, #"{"Stripe":"https://example.invalid"}"#, #"{"Wise":" "}"#] {
        #expect(throws: ProviderError.invalidLabel) { try ProviderSettings.validate(Data(text.utf8)) }
    }
}

@Test func providerReportsPreserveIntradayReceiptsAndBlockOutOfWindowResults() async throws {
    let api = ProviderAPI(provider: .stripe, account: "Main", credential: "rk_live_fixture")
    let response = Data(#"{"has_more":false,"data":[{"id":"txn_A","type":"charge","currency":"usd","status":"available","amount":10025,"fee":95,"created":1700000000}]}"#.utf8)
    let batch = try await api.fetch(from: providerDate.addingTimeInterval(-3600), through: providerDate) { _ in response }
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(), total: Money(exactText: "100.25", currency: "USD"),
                              issued: providerDate.addingTimeInterval(-3600), due: providerDate)
    let snapshot = try LedgerSnapshot(invoices: [invoice])
    let preview = try batch.preview(selected: [0: invoice.id], in: snapshot, zone: .gmt)
    #expect(preview.rows.first?.receipt?.receivedAt == providerDate)
    await #expect(throws: ProviderError.invalidResponse) {
        try await api.fetch(from: providerDate.addingTimeInterval(10), through: providerDate.addingTimeInterval(20)) { _ in response }
    }
    #expect(throws: ProviderError.credentials) {
        try ProviderAPI(provider: .paypal, account: "Main", credential: "rk_live_fixture")
            .request(from: providerDate.addingTimeInterval(-100), through: providerDate)
    }
    #expect(!ProviderSettings.valid("rk_live_fixture"))
}

@Test func providerWiseRejectsNonPaymentCreditsAndPreservesFractionalCutoffs() async throws {
    let api = ProviderAPI(provider: .wise, account: "Main", credential: "fixture", identifier: "123", balance: "456", currency: "USD")
    let types = ["CONVERSION", "TRANSFER", "CARD", "MONEY_ADDED", "REFUND", "OTHER", "DEPOSIT", ""]
    let rows = types.enumerated().map { i, type in
        let details = type.isEmpty ? "" : #""details":{"type":"\#(type)","senderName":"Example"},"#
        return #"{"type":"CREDIT","date":"2023-11-14T22:13:20.765Z","referenceNumber":"row-\#(i)",\#(details)"amount":{"value":20,"currency":"USD"},"totalFees":{"value":0,"currency":"USD"}}"#
    }
    let payload = Data(("{\"transactions\":[" + rows.joined(separator: ",") + "]}").utf8)
    let batch = try await api.fetch(from: providerDate.addingTimeInterval(-12.25), through: providerDate.addingTimeInterval(0.89)) { _ in payload }
    #expect(batch.payments.map(\.reference) == ["row-6"])
    #expect(batch.skipped == 7)
}
