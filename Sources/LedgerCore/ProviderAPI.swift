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
        }
    }

    func request(from: Date, through: Date) throws -> URLRequest {
        guard ProviderSettings.valid(account) else { throw ProviderError.invalidLabel }
        guard from < through, through.timeIntervalSince(from) <= 30 * 86400,
              from.timeIntervalSince1970 >= 0, through <= Date.now.addingTimeInterval(2) else {
            throw ProviderError.unsupported
        }
        guard !credential.isEmpty, credential.utf8.count <= 4096,
              credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ProviderError.credentials }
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
        case .paypal:
            url.path = "/v1/reporting/transactions"
            query = ["start_date": iso.string(from: from), "end_date": iso.string(from: through),
                     "fields": "transaction_info", "page_size": "100", "balance_affecting_records_only": "Y"]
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
            query = ["from": start, "to": end, "count": "100"]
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
        try await fetch(from: from, through: through, transport: Self.send)
    }

    func fetch(from: Date, through: Date, transport: @Sendable (URLRequest) async throws -> Data) async throws -> ProviderBatch {
        let request = try request(from: from, through: through)
        let data = try await transport(request)
        let report = try decode(data)
        // Reports use second-level cutoffs, even when DatePicker includes subseconds.
        let lower = from.timeIntervalSince1970.rounded(.down)
        let upper = through.timeIntervalSince1970.rounded(.down) + 1
        guard report.payments.allSatisfy({ (lower..<upper).contains($0.received.timeIntervalSince1970) }) else {
            throw ProviderError.invalidResponse
        }
        return report
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func send(_ request: URLRequest) async throws -> Data {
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
        var body = Data()
        for try await byte in bytes {
            guard body.count < 4_194_304 else { throw ProviderError.tooMany }
            body.append(byte)
        }
        return body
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
            guard !page.has_more else { throw ProviderError.tooMany }
            total = page.data.count
            for line in page.data where ["charge", "payment"].contains(line.type) && line.status == "available"
                && line.amount > 0 && line.exchange_rate == nil {
                try add(line.id, line.amount, line.fee, line.currency.uppercased(), line.created)
            }
        case .razorpay:
            let page = try decoder.decode(Razorpay.self, from: data)
            total = page.items.count
            guard total < 100 else { throw ProviderError.tooMany }
            for line in page.items where line.status == "captured" && line.amount_refunded == 0 &&
                !line.international && line.currency == "INR" {
                guard let fee = line.fee else { continue }
                try add(line.id, line.amount, fee, line.currency, line.created_at)
            }
        case .paypal:
            let page = try decoder.decode(PayPal.self, from: data)
            total = page.transaction_details.count
            guard total == page.total_items else { throw ProviderError.tooMany }
            for line in page.transaction_details.map(\.transaction_info) {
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
                guard !line.transaction_id.isEmpty else { throw ProviderError.invalidResponse }
                let id = line.transaction_id + ":" + line.transaction_event_code
                rows.append(try ProviderPayment(reference: id, gross: Money(exactText: amount.value, currency: amount.currency_code),
                                                fee: fee, received: instant(line.transaction_initiation_date)))
            }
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
