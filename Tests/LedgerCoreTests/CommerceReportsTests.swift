import Foundation
@testable import LedgerCore
import Testing

private let commerceEnd = Date(timeIntervalSince1970: 1_700_000_000)
private let commerceStart = commerceEnd.addingTimeInterval(-3600)

// Single-page fixture adapter. Live WooCommerce always requires the server's own totals.
private extension CommerceReports {
    static func fetch(_ api: ProviderAPI, from: Date, through: Date,
                      transport: @Sendable (URLRequest) async throws -> Data) async throws -> ProviderBatch {
        try await fetchReport(api, from: from, through: through) { request, _ in
            let data = try await transport(request)
            guard api.provider == .woocommerce else { return (data, nil, nil) }
            let count = try #require((JSONSerialization.jsonObject(with: data) as? [Any])?.count)
            return (data, count, count == 0 ? 0 : 1)
        }
    }
}

private func wooFixture(_ id: Int) -> String {
    """
    {"id":\(id),"status":"processing","date_paid_gmt":"2023-11-14T22:13:20",
    "transaction_id":"ch_\(id)","payment_method":"woocommerce_payments","currency":"USD","total":"37.85",
    "refunds":[],"fee_lines":[{"total":"8.93"}],"meta_data":[
    {"key":"_wcpay_mode","value":"prod"},{"key":"_wcpay_transaction_fee","value":"1.05"},
    {"key":"_wcpay_transaction_fee_currency","value":"USD"},{"key":"ignored","value":{"items":[]}}]}
    """
}

private func freemiusFixture(_ id: Int) -> String {
    """
    {"id":"\(id)","plugin_id":"204","type":"payment","source":0,"environment":0,"refund_reason":null,
    "gateway":"stripe","currency":"eur","created":"2023-11-14 22:13:20","gross":82.15,"gateway_fee":2.47,"vat":0}
    """
}

private func commerceJSON(_ rows: [String], freemius: Bool = false) -> Data {
    let array = "[" + rows.joined(separator: ",") + "]"
    return Data((freemius ? "{\"payments\":" + array + "}" : array).utf8)
}

@Test func wooCommerceRequiresCapturedLivePaymentsAndVerifiableFees() async throws {
    let api = ProviderAPI(provider: .woocommerce, account: "Shop", credential: "cs_" + String(repeating: "1", count: 40),
                          identifier: "ck_" + String(repeating: "2", count: 40), balance: "shop.example.org")
    let rows = [wooFixture(1),
                wooFixture(2).replacingOccurrences(of: "prod", with: "test"),
                wooFixture(3).replacingOccurrences(of: "processing", with: "pending"),
                wooFixture(4).replacingOccurrences(of: "\"refunds\":[]", with: "\"refunds\":[{\"id\":22}]"),
                wooFixture(5).replacingOccurrences(of: "2023-11-14T22:13:20", with: ""),
                wooFixture(6).replacingOccurrences(of: "_wcpay_transaction_fee_currency", with: "_missing"),
                wooFixture(7).replacingOccurrences(of: "woocommerce_payments", with: "stripe"),
                wooFixture(8).replacingOccurrences(of: "22:13:20", with: "10:00:00")]
    let batch = try await CommerceReports.fetch(api, from: commerceStart, through: commerceEnd) { request in
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.url?.host == "shop.example.org")
        #expect(request.url?.scheme == "https")
        #expect(request.url?.path == "/wp-json/wc/v3/orders")
        #expect(request.url?.absoluteString.contains("cs_") == false)
        let auth = Data((api.identifier + ":" + api.credential).utf8).base64EncodedString()
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + auth)
        return commerceJSON(rows)
    }
    #expect(batch.skipped == 7)
    #expect(batch.payments.count == 1)
    let item = try #require(batch.payments.first)
    #expect(item.reference == "ch_1")
    #expect(item.gross.decimalText == "37.85")
    #expect(item.fee?.decimalText == "1.05")
    #expect(item.received == commerceEnd)
    let duplicate = commerceJSON([wooFixture(1), wooFixture(2).replacingOccurrences(of: "ch_2", with: "ch_1")])
    #expect(throws: ProviderError.invalidResponse) {
        try CommerceReports.decode(duplicate, provider: .woocommerce, account: "Shop")
    }
}

@Test func wooCommerceRejectsInvalidDestinationBeforeTransport() async throws {
    for host in ["localhost", "shop.local", "127.0.0.1", "shop.example.org:443", "shop.example.org/path",
                 "https://example.org", "account@shop.example.org", "shop.example.org?x", "a..org", "shop.example.org\n"] {
        let api = ProviderAPI(provider: .woocommerce, account: "Shop", credential: "cs_" + String(repeating: "1", count: 40),
                              identifier: "ck_" + String(repeating: "2", count: 40), balance: host)
        await #expect(throws: ProviderError.credentials) {
            try await CommerceReports.fetch(api, from: commerceStart, through: commerceEnd) { _ in
                Issue.record("Invalid host reached transport")
                return Data()
            }
        }
    }
}

@Test func wooCommerceReconcilesProcessorNetAgainstOrderTotal() throws {
    func fixture(_ id: Int, _ value: String) -> String {
        wooFixture(id).replacingOccurrences(of: "\"key\":\"ignored\",\"value\":{\"items\":[]}",
                                            with: "\"key\":\"_wcpay_net\",\"value\":" + value)
    }
    let data = commerceJSON([fixture(1, "36.80"), fixture(2, "\"36.80\""), fixture(3, "\"36.79\""),
                             fixture(4, "null"), fixture(5, "\"invalid\""), wooFixture(6)])
    let batch = try CommerceReports.decode(data, provider: .woocommerce, account: "Shop")
    #expect(batch.skipped == 3)
    #expect(batch.payments.map(\.reference) == ["ch_1", "ch_2", "ch_6"])
}

@Test func wooCommerceRequiresConsistentHeaderCountsAndOrder() async throws {
    let api = ProviderAPI(provider: .woocommerce, account: "Shop", credential: "cs_" + String(repeating: "1", count: 40),
                          identifier: "ck_" + String(repeating: "2", count: 40), balance: "shop.example.org")
    let row = commerceJSON([wooFixture(1)])
    let invalid: [(Int?, Int?)] = [(nil, 1), (1, nil), (0, 0), (2, 1), (1, 2), (-1, 1)]
    for (total, pages) in invalid {
        await #expect(throws: ProviderError.invalidResponse) {
            try await CommerceReports.fetchReport(api, from: commerceStart, through: commerceEnd) { _, _ in
                (row, total, pages)
            }
        }
    }
    let first = commerceJSON((2...101).map(wooFixture))
    let batch = try await CommerceReports.fetchReport(api, from: commerceStart, through: commerceEnd) { request, remaining in
        let url = try #require(request.url)
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value
        if page == "1" {
            #expect(remaining == 4_194_304)
            return (first, 101, 2)
        }
        #expect(remaining == 4_194_304 - first.count)
        #expect(page == "2")
        return (commerceJSON([wooFixture(102)]), 101, 2)
    }
    #expect(batch.payments.count == 101)
    await #expect(throws: ProviderError.tooMany) {
        try await CommerceReports.fetchReport(api, from: commerceStart, through: commerceEnd) { _, remaining in
            #expect(remaining == 4_194_304)
            return (first + Data(repeating: 32, count: 4_194_304 - first.count), 101, 2)
        }
    }
    for changedTotal in [true, false] {
        await #expect(throws: ProviderError.invalidResponse) {
            try await CommerceReports.fetchReport(api, from: commerceStart, through: commerceEnd) { _, remaining in
                if remaining == 4_194_304 { return (first, 101, 2) }
                if changedTotal { return (commerceJSON([wooFixture(102), wooFixture(103)]), 102, 2) }
                return (row, 101, 2) // Unique ID, but lower than the first page's last ID.
            }
        }
    }
}

@Test func freemiusExcludesRefundedSandboxMigratedDisputedAndTaxedRows() throws {
    let fixture = commerceJSON([freemiusFixture(1),
                                freemiusFixture(2).replacingOccurrences(of: "\"environment\":0", with: "\"environment\":1"),
                                freemiusFixture(3).replacingOccurrences(of: "\"source\":0", with: "\"source\":3"),
                                freemiusFixture(4).replacingOccurrences(of: "\"vat\":0", with: "\"vat\":3"),
                                freemiusFixture(5).replacingOccurrences(of: "null", with: "\"Refunded\""),
                                freemiusFixture(6),
                                #"{"id":"7","plugin_id":"204","type":"disputed","bound_payment_id":"6","source":0,"environment":0}"#],
                               freemius: true)
    let batch = try CommerceReports.decode(fixture, provider: .freemius, account: "Product")
    #expect(batch.skipped == 6)
    #expect(batch.payments.count == 1)
    let item = try #require(batch.payments.first)
    #expect(item.reference == "1")
    #expect(item.received == commerceEnd)
    #expect(item.gross.currency == "EUR")
    #expect(item.gross.decimalText == "82.15")
    #expect(item.fee?.decimalText == "2.47")
}

@Test func freemiusBoundsPaginationAndProductScope() async throws {
    let api = ProviderAPI(provider: .freemius, account: "Shop", credential: "fixture", identifier: "204")
    let first = commerceJSON((1...50).map(freemiusFixture), freemius: true)
    let batch = try await CommerceReports.fetch(api, from: commerceStart, through: commerceEnd) { request in
        let url = try #require(request.url)
        #expect(url.host == "api.freemius.com")
        #expect(url.path == "/v1/products/204/payments.json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(!url.absoluteString.contains("fixture"))
        #expect(url.absoluteString.contains("filter=not_refunded"))
        if url.absoluteString.contains("offset=0") { return first }
        #expect(url.absoluteString.contains("offset=50"))
        return commerceJSON([freemiusFixture(51)], freemius: true)
    }
    #expect(batch.payments.count == 51)
    await #expect(throws: ProviderError.invalidResponse) {
        try await CommerceReports.fetch(api, from: commerceStart, through: commerceEnd) { _ in first }
    }
    await #expect(throws: ProviderError.invalidResponse) {
        try await CommerceReports.fetch(api, from: commerceStart, through: commerceEnd) { _ in
            commerceJSON([freemiusFixture(1).replacingOccurrences(of: "204", with: "205")], freemius: true)
        }
    }
}
