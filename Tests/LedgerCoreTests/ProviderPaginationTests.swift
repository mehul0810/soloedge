import Foundation
@testable import LedgerCore
import Testing

private let reportEnd = Date(timeIntervalSince1970: 1_700_000_000)
private let reportStart = reportEnd.addingTimeInterval(-300)

private func parameter(_ name: String, in request: URLRequest) -> String? {
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
        .queryItems?.first(where: { $0.name == name })?.value
}

private func stripePage(_ id: String, more: Bool, type: String = "charge") -> Data {
    Data("""
    {"has_more":\(more),"url":"https://example.invalid/page","data":[
      {"id":"\(id)","type":"\(type)","currency":"usd","status":"available","amount":500,"fee":40,"created":1700000000}
    ]}
    """.utf8)
}

private func paypalPage(_ page: Int, _ range: Range<Int>, total: Int = 101, account: String = "Sample") -> Data {
    let rows = range.map { index in
        """
        {"transaction_info":{"transaction_id":"pay\(index)","transaction_event_code":"T0006","transaction_status":"S",
         "transaction_initiation_date":"2023-11-14T22:13:20Z","transaction_amount":{"currency_code":"USD","value":"5"}}}
        """
    }
    return Data("""
    {"page":\(page),"total_items":\(total),"total_pages":2,"account_number":"\(account)",
     "links":[{"rel":"next","href":"https://example.invalid/payment"}],"transaction_details":[\(rows.joined(separator: ","))]}
    """.utf8)
}

private func razorpayPage(_ range: Range<Int>, count: Int? = nil) -> Data {
    let rows = range.map { index in
        """
        {"id":"pay_\(index)","status":"captured","currency":"INR","amount":500,
         "created_at":1700000000,"amount_refunded":0,"fee":10,"international":false}
        """
    }
    return Data("""
    {"count":\(count ?? rows.count),"items":[\(rows.joined(separator: ","))]}
    """.utf8)
}

@Test func stripeCursorUsesLastRawIDAndRejectsLoopsAndPartialReports() async throws {
    let api = ProviderAPI(provider: .stripe, account: "Main", credential: "rk_live_fixture")
    let report = try await api.fetch(from: reportStart, through: reportEnd) { request in
        #expect(request.url?.host == "api.stripe.com")
        #expect(request.httpMethod == "GET")
        #expect(parameter("created[lte]", in: request) == "1700000000")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer rk_live_fixture")
        if let cursor = parameter("starting_after", in: request) {
            #expect(cursor == "txn_refund")
            return stripePage("txn_charge", more: false)
        }
        return stripePage("txn_refund", more: true, type: "refund")
    }
    #expect(report.payments.map(\.reference) == ["txn_charge"])
    #expect(report.skipped == 1)
    for last in [stripePage("txn_1", more: false), Data("{}".utf8), Data(#"{"has_more":false,"data":[]}"#.utf8)] {
        await #expect(throws: ProviderError.invalidResponse) {
            try await api.fetch(from: reportStart, through: reportEnd) { request in
                parameter("starting_after", in: request) == nil ? stripePage("txn_1", more: true) : last
            }
        }
    }
    await #expect(throws: ProviderError.permission) {
        try await api.fetch(from: reportStart, through: reportEnd) { request in
            if parameter("starting_after", in: request) != nil { throw ProviderError.permission }
            return stripePage("txn_1", more: true)
        }
    }
}

@Test func stripeLimitsAggregateBytesAndCursorCount() async throws {
    let api = ProviderAPI(provider: .stripe, account: "Main", credential: "rk_live_fixture")
    await #expect(throws: ProviderError.tooMany) {
        try await api.fetch(from: reportStart, through: reportEnd) { request in
            let token = parameter("starting_after", in: request) ?? "txn"
            return stripePage(token + "x", more: true)
        }
    }
    await #expect(throws: ProviderError.tooMany) {
        try await api.fetch(from: reportStart, through: reportEnd) { request in
            let first = parameter("starting_after", in: request) == nil
            return stripePage(first ? "txn_A" : "txn_B", more: first) + Data(repeating: 32, count: 2_097_152)
        }
    }
}

@Test func paypalPagesRequireConsistentAccountCountsAndDistinctEvents() async throws {
    let api = ProviderAPI(provider: .paypal, account: "Main", credential: "fixture")
    let first = paypalPage(1, 0..<100)
    let report = try await api.fetch(from: reportStart, through: reportEnd) { request in
        #expect(request.url?.host == "api-m.paypal.com")
        #expect(parameter("page_size", in: request) == "100")
        if parameter("page", in: request) == "1" { return first }
        #expect(parameter("page", in: request) == "2")
        return paypalPage(2, 100..<101)
    }
    #expect(report.payments.count == 101)
    #expect(report.payments.last?.reference == "pay100:T0006")
    for second in [paypalPage(2, 99..<100), paypalPage(1, 100..<101), paypalPage(2, 100..<101, account: "Other"),
                   paypalPage(2, 100..<102, total: 102), paypalPage(2, 100..<100)] {
        await #expect(throws: ProviderError.invalidResponse) {
            try await api.fetch(from: reportStart, through: reportEnd) { request in
                parameter("page", in: request) == "1" ? first : second
            }
        }
    }
    await #expect(throws: ProviderError.tooMany) {
        try await api.fetch(from: reportStart, through: reportEnd) { _ in paypalPage(1, 0..<100, total: 1001) }
    }
}

@Test func razorpayRequiresTerminalPageAndValidatesEveryOffset() async throws {
    let api = ProviderAPI(provider: .razorpay, account: "Main", credential: "fixture", identifier: "rzp_live_fixture")
    let report = try await api.fetch(from: reportStart, through: reportEnd) { request in
        #expect(request.url?.host == "api.razorpay.com")
        #expect(parameter("count", in: request) == "100")
        let skip = try #require(Int(parameter("skip", in: request) ?? ""))
        #expect(skip.isMultiple(of: 100))
        return razorpayPage(skip..<min(1000, skip + 100))
    }
    #expect(report.payments.count == 1_000)
    #expect(report.payments.last?.reference == "pay_999")
    await #expect(throws: ProviderError.tooMany) {
        try await api.fetch(from: reportStart, through: reportEnd) { request in
            let skip = try #require(Int(parameter("skip", in: request) ?? ""))
            return razorpayPage(skip..<(skip + 100))
        }
    }
    for page in [razorpayPage(0..<100), razorpayPage(0..<1, count: 2)] {
        await #expect(throws: ProviderError.invalidResponse) {
            try await api.fetch(from: reportStart, through: reportEnd) { _ in page }
        }
    }
}

@Test func genericReportAPIDoesNotHandleStoreCredentials() throws {
    for provider in [PaymentProvider.woocommerce, .freemius] {
        let api = ProviderAPI(provider: provider, account: "Main", credential: "fixture")
        #expect(api.host.isEmpty)
        #expect(throws: ProviderError.unsupported) { try api.request(from: reportStart, through: reportEnd) }
        #expect(throws: ProviderError.unsupported) { try api.decode(Data()) }
    }
}
