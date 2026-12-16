import Foundation

/// Deliberately excludes mutation endpoints, redirects, webhooks and background polling.
public struct ProviderAPI: Sendable {
    public let provider: PaymentProvider
    public let account: String
    public let credential: String
    public let identifier: String
    public let balance: String
    public let currency: String

    public init(provider: PaymentProvider, account: String, credential: String,
                identifier: String = "", balance: String = "", currency: String = "") {
        self.provider = provider
        self.account = account
        self.credential = credential
        self.identifier = identifier
        self.balance = balance
        self.currency = currency
    }

    public var host: String {
        switch provider {
        case .paypal: "api-m.paypal.com"
        case .stripe: "api.stripe.com"
        case .razorpay: "api.razorpay.com"
        case .wise: "api.wise.com"
        case .woocommerce, .freemius: ""
        }
    }

    func request(from: Date, through: Date) throws -> URLRequest {
        guard !host.isEmpty else { throw ProviderError.unsupported }
        guard ProviderSettings.valid(account) else { throw ProviderError.invalidLabel }
        guard from < through, through.timeIntervalSince(from) <= 30 * 86400,
              from.timeIntervalSince1970 >= 0, through <= Date.now.addingTimeInterval(2) else {
            throw ProviderError.unsupported
        }
        guard !credential.isEmpty, credential.utf8.count <= 4096,
              credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ProviderError.credentials }
        if credential.hasPrefix("cs_") || credential.hasPrefix("ck_") { throw ProviderError.credentials }
        if provider != .stripe && ["sk_live_", "sk_test_", "rk_live_", "rk_test_"].contains(where: credential.hasPrefix) {
            throw ProviderError.credentials
        }
        let start = String(Int(from.timeIntervalSince1970)), end = String(Int(through.timeIntervalSince1970))
        let iso = ISO8601DateFormatter()
        var auth = "Bearer " + credential
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        let query: [String: String]
        switch provider {
        case .woocommerce, .freemius: throw ProviderError.unsupported
        case .paypal:
            url.path = "/v1/reporting/transactions"
            query = ["start_date": iso.string(from: from), "end_date": iso.string(from: through),
                     "fields": "transaction_info", "page": "1", "page_size": "100", "balance_affecting_records_only": "Y"]
        case .stripe:
            guard credential.hasPrefix("rk_live_") else { throw ProviderError.credentials }
            url.path = "/v1/balance_transactions"
            query = ["created[gte]": start, "created[lte]": end, "limit": "100"]
        case .razorpay:
            guard identifier.hasPrefix("rzp_live_"), identifier.utf8.count <= 100,
                  identifier.utf8.allSatisfy({ $0 == 95 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { throw ProviderError.credentials }
            auth = "Basic " + Data((identifier + ":" + credential).utf8).base64EncodedString()
            url.path = "/v1/payments"
            query = ["from": start, "to": end, "count": "100", "skip": "0"]
        case .wise:
            guard [identifier, balance].allSatisfy({ (Int64($0) ?? 0) > 0 &&
                $0.utf8.allSatisfy { (48...57).contains($0) } }),
                currency.utf8.count == 3, currency.utf8.allSatisfy({ (65...90).contains($0) }) else {
                throw ProviderError.credentials
            }
            url.path = "/2026Q4/profiles/\(identifier)/balance-statements/\(balance)/statement.json"
            query = ["currency": currency, "intervalStart": iso.string(from: from),
                     "intervalEnd": iso.string(from: through), "type": "COMPACT"]
        }
        url.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let address = url.url else { throw ProviderError.invalidResponse }
        var request = URLRequest(url: address)
        request.httpMethod = "GET"
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public func fetch(from: Date, through: Date) async throws -> ProviderBatch {
        try await pages(from: from, through: through) { request, remaining in
            try await Self.sendReport(request, maxBytes: remaining).0
        }
    }

    func fetch(from: Date, through: Date, transport: @Sendable (URLRequest) async throws -> Data) async throws -> ProviderBatch {
        try await pages(from: from, through: through) { request, _ in try await transport(request) }
    }

    private func pages(from: Date, through: Date,
                       transport: @Sendable (URLRequest, Int) async throws -> Data) async throws -> ProviderBatch {
        var request = try request(from: from, through: through)
        // Reports use second-level cutoffs even when DatePicker includes subseconds.
        let lower = from.timeIntervalSince1970.rounded(.down)
        let upper = through.timeIntervalSince1970.rounded(.down) + 1
        var progress = Pagination(window: lower..<upper)
        var remaining = Self.byteLimit
        var payments = [ProviderPayment]()
        var skipped = 0
        while true {
            try Task.checkCancellation()
            let data = try await transport(request, remaining)
            try Task.checkCancellation()
            guard data.count <= remaining else { throw ProviderError.tooMany }
            remaining -= data.count
            progress.next = nil
            let report: ProviderBatch
            do { report = try decode(data, progress: &progress) }
            catch is DecodingError { throw ProviderError.invalidResponse }
            guard report.payments.allSatisfy({ (lower..<upper).contains($0.received.timeIntervalSince1970) }) else {
                throw ProviderError.invalidResponse
            }
            payments.append(contentsOf: report.payments)
            skipped += report.skipped
            guard let next = progress.next else {
                return ProviderBatch(provider: provider, account: account, payments: payments, skipped: skipped)
            }
            // Razorpay has no has_more. One extra empty page proves an exact multiple of 100.
            let limit = PaymentCSV.maxRows / 100 + (provider == .razorpay ? 1 : 0)
            guard progress.page < limit, remaining > 0 else { throw ProviderError.tooMany }
            progress.page += 1
            // Only change our own query. Never follow links or URLs supplied in JSON.
            guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw ProviderError.invalidResponse
            }
            parts.queryItems = (parts.queryItems ?? []).filter { $0.name != next.name } + [next]
            guard let updated = parts.url, updated.host == host else { throw ProviderError.invalidResponse }
            request.url = updated
        }
    }

    private static let byteLimit = 4_194_304

    private struct Pagination {
        let window: Range<Double>?
        var page = 1
        var next: URLQueryItem?
        var ids = Set<String>()
        var expected: Int?
        var paypalAccount: String?

        mutating func record(_ id: String, at instant: Double) throws {
            guard (1...160).contains(id.utf8.count),
                  id.wholeMatch(of: /[A-Za-z0-9_:-]+/) != nil,
                  window?.contains(instant) != false, ids.insert(id).inserted else {
                throw ProviderError.invalidResponse
            }
            guard ids.count <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func sendReport(_ request: URLRequest, maxBytes: Int) async throws -> (Data, Int?, Int?) {
        guard maxBytes > 0, maxBytes <= byteLimit else { throw ProviderError.tooMany }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.host == request.url?.host else {
            throw ProviderError.invalidResponse
        }
        guard http.statusCode != 401 && http.statusCode != 403 else { throw ProviderError.permission }
        guard http.statusCode == 200 else { throw ProviderError.unavailable }
        guard http.expectedContentLength <= maxBytes else { throw ProviderError.tooMany }
        var body = Data()
        for try await byte in bytes {
            guard body.count < maxBytes else { throw ProviderError.tooMany }
            body.append(byte)
        }
        return (body, http.value(forHTTPHeaderField: "X-WP-Total").flatMap(Int.init),
                http.value(forHTTPHeaderField: "X-WP-TotalPages").flatMap(Int.init))
    }

    private struct Stripe: Decodable {
        let has_more: Bool
        let data: [Item]
        struct Item: Decodable {
            let id, type, currency, status: String
            let amount, fee, created: Int64
            let exchange_rate: Decimal?
        }
    }

    private struct Razorpay: Decodable {
        let count: Int?
        let items: [Item]
        struct Item: Decodable {
            let id, status, currency: String
            let amount, created_at, amount_refunded: Int64
            let fee: Int64?
            let international: Bool
        }
    }

    private struct PayPal: Decodable {
        let total_items: Int
        let page, total_pages: Int?
        let account_number: String?
        let transaction_details: [Row]
        struct Row: Decodable { let transaction_info: Item }
        struct Amount: Decodable { let currency_code, value: String }
        struct Item: Decodable {
            let transaction_id, transaction_event_code, transaction_initiation_date, transaction_status: String
            let transaction_amount: Amount
            let fee_amount: Amount?
        }
    }

    private struct Wise: Decodable {
        let transactions: [Item]
        struct Details: Decodable {
            let type: String?
            let senderName: String?
        }
        struct Amount: Decodable { let currency: String; let value: Decimal }
        struct Item: Decodable {
            let type, date, referenceNumber: String
            let amount, totalFees: Amount
            let details: Details?
        }
    }

    func decode(_ data: Data) throws -> ProviderBatch {
        var progress = Pagination(window: nil)
        let batch = try decode(data, progress: &progress)
        guard progress.next == nil else { throw ProviderError.tooMany }
        return batch
    }

    private func decode(_ data: Data, progress: inout Pagination) throws -> ProviderBatch {
        guard data.count <= Self.byteLimit else { throw ProviderError.tooMany }
        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        func instant(_ value: String) throws -> Date {
            guard let date = iso.date(from: value) ?? fractional.date(from: value) else {
                throw ProviderError.invalidResponse
            }
            return date
        }
        var rows: [ProviderPayment] = []
        let total: Int
        func add(_ id: String, _ amount: Int64, _ fee: Int64, _ currency: String, _ date: Int64) throws {
            // Only explicitly supported currency scales. Never guess minor units.
            let units: Decimal
            switch currency {
            case "USD", "INR", "EUR", "GBP", "AUD", "CAD", "SGD", "NZD", "CHF", "AED", "HKD": units = 100
            case "JPY" where provider == .stripe: units = 1
            default: return
            }
            rows.append(try ProviderPayment(reference: id, gross: Money(Decimal(amount) / units, currency),
                                             fee: fee == 0 ? nil : Money(Decimal(fee) / units, currency),
                                             received: Date(timeIntervalSince1970: Double(date))))
        }
        switch provider {
        case .stripe:
            let page = try decoder.decode(Stripe.self, from: data)
            total = page.data.count
            guard total <= 100 else { throw ProviderError.tooMany }
            guard progress.page == 1 || total > 0 else { throw ProviderError.invalidResponse }
            for line in page.data { try progress.record(line.id, at: Double(line.created)) }
            if page.has_more {
                guard progress.window != nil else { throw ProviderError.tooMany }
                guard let cursor = page.data.last?.id else { throw ProviderError.invalidResponse }
                progress.next = URLQueryItem(name: "starting_after", value: cursor)
            }
            for line in page.data where ["charge", "payment"].contains(line.type) && line.status == "available"
                && line.amount > 0 && line.exchange_rate == nil {
                try add(line.id, line.amount, line.fee, line.currency.uppercased(), line.created)
            }
        case .razorpay:
            let page = try decoder.decode(Razorpay.self, from: data)
            total = page.items.count
            guard total <= 100 else { throw ProviderError.tooMany }
            guard (progress.window == nil && page.count == nil) || page.count == total else {
                throw ProviderError.invalidResponse
            }
            for line in page.items { try progress.record(line.id, at: Double(line.created_at)) }
            if total == 100 {
                progress.next = URLQueryItem(name: "skip", value: String(progress.ids.count))
            }
            for line in page.items where line.status == "captured" && line.amount_refunded == 0 &&
                !line.international && line.currency == "INR" {
                guard let fee = line.fee else { continue }
                try add(line.id, line.amount, fee, line.currency, line.created_at)
            }
        case .paypal:
            let page = try decoder.decode(PayPal.self, from: data)
            total = page.transaction_details.count
            guard total <= 100, page.total_items <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
            if progress.window == nil && total != page.total_items { throw ProviderError.tooMany }
            guard page.total_items >= 0 else { throw ProviderError.invalidResponse }
            let pages = (page.total_items + 99) / 100
            if progress.page == 1 {
                progress.expected = page.total_items
                progress.paypalAccount = page.account_number
            }
            guard progress.expected == page.total_items, progress.paypalAccount == page.account_number,
                  (progress.window == nil && page.page == nil || page.page == progress.page),
                  (progress.window == nil && page.total_pages == nil || page.total_pages == pages ||
                    page.total_items == 0 && page.total_pages == 1),
                  total == min(100, page.total_items - progress.ids.count) else {
                throw ProviderError.invalidResponse
            }
            if progress.page < pages {
                progress.next = URLQueryItem(name: "page", value: String(progress.page + 1))
            }
            for line in page.transaction_details.map(\.transaction_info) {
                guard !line.transaction_id.isEmpty, !line.transaction_event_code.isEmpty else {
                    throw ProviderError.invalidResponse
                }
                let id = line.transaction_id + ":" + line.transaction_event_code
                let received = try instant(line.transaction_initiation_date)
                try progress.record(id, at: received.timeIntervalSince1970)
                let amount = line.transaction_amount
                guard line.transaction_status == "S",
                      ["T0000","T0002","T0003","T0004","T0005","T0006","T0007","T0011","T0012"].contains(line.transaction_event_code),
                      !amount.value.hasPrefix("-") else { continue }
                var fee: Money?
                if let raw = line.fee_amount {
                    guard raw.currency_code == amount.currency_code else { continue }
                    let value = raw.value.hasPrefix("-") ? String(raw.value.dropFirst()) : raw.value
                    if !["0", "0.0", "0.00", "0.000"].contains(value) {
                        guard raw.value.hasPrefix("-") else { continue }
                        fee = try Money(exactText: value, currency: raw.currency_code)
                    }
                }
                rows.append(try ProviderPayment(reference: id, gross: Money(exactText: amount.value, currency: amount.currency_code),
                                                fee: fee, received: received))
            }
        case .woocommerce, .freemius: throw ProviderError.unsupported
        case .wise:
            let page = try decoder.decode(Wise.self, from: data)
            total = page.transactions.count
            guard total <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
            // Wise also represents refunds, top-ups and currency conversions as credits.
            for line in page.transactions where line.type == "CREDIT" && line.details?.type == "DEPOSIT" &&
                line.details?.senderName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false &&
                line.totalFees.value == 0 &&
                line.amount.currency == currency && line.amount.value > 0 {
                rows.append(try ProviderPayment(reference: line.referenceNumber, gross: Money(line.amount.value, currency),
                                                fee: nil, received: instant(line.date)))
            }
        }
        return ProviderBatch(provider: provider, account: account, payments: rows, skipped: total - rows.count)
    }
}
