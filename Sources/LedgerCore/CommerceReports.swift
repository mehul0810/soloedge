import Foundation

/// A report is a preview, never a posting. No customer profile or raw order is retained.
public enum CommerceReports {
    private static let maxBytes = 4_194_304

    public static func decode(_ data: Data, provider: PaymentProvider, account: String) throws -> ProviderBatch {
        var report = Report(provider: provider, account: account)
        _ = try report.read(data)
        return try report.batch()
    }

    // Only fixture transports exercise commerce requests. The app imports local files.
    static func fetchReport(_ api: ProviderAPI, from: Date, through: Date,
                            transport: @Sendable (URLRequest, Int) async throws -> (Data, Int?, Int?)) async throws -> ProviderBatch {
        guard ProviderSettings.valid(api.account) else { throw ProviderError.invalidLabel }
        guard from < through, from.timeIntervalSince1970 >= 0, through <= Date.now.addingTimeInterval(2),
              through.timeIntervalSince(from) <= 30 * 86400 else { throw ProviderError.unsupported }
        let lower = from.timeIntervalSince1970.rounded(.down)
        let upper = through.timeIntervalSince1970.rounded(.down) + 1
        var report = Report(provider: api.provider, account: api.account,
                            product: api.provider == .freemius ? api.identifier : nil, window: lower..<upper)
        let size = api.provider == .woocommerce ? 100 : 50
        var offset = 0
        var expected: Int?
        while true {
            try Task.checkCancellation()
            guard report.remaining > 0 else { throw ProviderError.tooMany }
            let request = try request(api, from: from, through: through, offset: offset, size: size)
            let (data, total, pages) = try await transport(request, report.remaining)
            try Task.checkCancellation()
            let count = try report.read(data)
            guard count <= size else { throw ProviderError.invalidResponse }
            if api.provider == .woocommerce {
                guard let total, let pages, total >= offset, expected == nil || expected == total else {
                    throw ProviderError.invalidResponse
                }
                guard total <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
                guard pages == (total + size - 1) / size, count == min(total - offset, size) else {
                    throw ProviderError.invalidResponse
                }
                expected = total
                if offset + count == total { return try report.batch() }
            } else if count < size {
                return try report.batch()
            }
            offset += count
            // Permit one empty page to prove the final exact multiple. Never follow server links.
            guard offset <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
        }
    }

    /// Accept only a bare ASCII DNS name. No URL components, IP literals, port or local names.
    public static func validStoreHost(_ host: String) -> Bool {
        guard host.utf8.count <= 253, host.utf8.allSatisfy({ $0 < 128 }) else { return false }
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let suffix = labels.last, suffix.wholeMatch(of: /[a-z]{2,63}/) != nil,
              !["local", "localhost", "internal", "lan", "home", "arpa", "onion"].contains(String(suffix)) else {
            return false
        }
        return labels.allSatisfy {
            (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
                !$0.hasPrefix("xn--") && $0.wholeMatch(of: /[a-z0-9-]+/) != nil
        }
    }

    private static func request(_ api: ProviderAPI, from: Date, through: Date,
                                offset: Int, size: Int) throws -> URLRequest {
        var url = URLComponents()
        url.scheme = "https"
        let authorization: String
        let query: [String: String]
        switch api.provider {
        case .woocommerce:
            guard validStoreHost(api.balance), api.identifier.wholeMatch(of: /ck_[0-9a-f]{40}/) != nil,
                  api.credential.wholeMatch(of: /cs_[0-9a-f]{40}/) != nil else { throw ProviderError.credentials }
            url.host = api.balance.lowercased()
            url.path = "/wp-json/wc/v3/orders"
            // Filtering by creation would miss older orders paid during this window.
            // Subsequent edits are possible, so bound paid dates locally, not modified_before.
            let start = Date(timeIntervalSince1970: from.timeIntervalSince1970.rounded(.down) - 1)
            query = ["per_page": String(size), "page": String(offset / size + 1),
                     "dates_are_gmt": "true", "modified_after": ISO8601DateFormatter().string(from: start),
                     "orderby": "id", "order": "asc",
                     "_fields": "id,status,date_paid_gmt,transaction_id,payment_method,currency,total,refunds,meta_data"]
            authorization = "Basic " + Data((api.identifier + ":" + api.credential).utf8).base64EncodedString()
        case .freemius:
            guard positiveID(api.identifier), (1...4096).contains(api.credential.utf8.count),
                  api.credential.utf8.allSatisfy({ (33...126).contains($0) }),
                  !["ck_", "cs_", "sk_", "rk_", "rzp_"].contains(where: api.credential.hasPrefix)
            else { throw ProviderError.credentials }
            url.host = "api.freemius.com"
            url.path = "/v1/products/\(api.identifier)/payments.json"
            let utc = formatter("yyyy-MM-dd HH:mm:ss")
            query = ["count": String(size), "offset": String(offset), "filter": "not_refunded",
                     "from": utc.string(from: from), "to": utc.string(from: through),
                     "fields": "id,plugin_id,created,environment,source,type,refund_reason,bound_payment_id,gateway,gross,gateway_fee,vat,currency"]
            authorization = "Bearer " + api.credential
        default: throw ProviderError.unsupported
        }
        url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let address = url.url, address.host == url.host else { throw ProviderError.credentials }
        var request = URLRequest(url: address)
        request.httpMethod = "GET"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func positiveID(_ id: String) -> Bool {
        (Int64(id) ?? 0) > 0 && id.wholeMatch(of: /[1-9][0-9]{0,18}/) != nil
    }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = .gmt
        date.dateFormat = pattern
        date.isLenient = false
        return date
    }

    private struct Report {
        let provider: PaymentProvider
        let account: String
        var product: String?
        var window: Range<Double>?
        var remaining = maxBytes
        var ids = Set<String>()
        var excluded = Set<String>()
        var payments = [ProviderPayment]()
        var references = Set<String>()
        var previousOrderID: Int64 = 0

        mutating func read(_ data: Data) throws -> Int {
            guard ProviderSettings.valid(account) else { throw ProviderError.invalidLabel }
            guard data.count <= remaining else { throw ProviderError.tooMany }
            remaining -= data.count
            let decoder = JSONDecoder()
            do {
                switch provider {
                case .woocommerce:
                    let orders = try decoder.decode([Order].self, from: data)
                    let utc = formatter("yyyy-MM-dd'T'HH:mm:ss")
                    for order in orders {
                        // Only our own GET requests specify orderby=id&order=asc.
                        if window != nil {
                            guard order.id > previousOrderID else { throw ProviderError.invalidResponse }
                            previousOrderID = order.id
                        }
                        try record(String(order.id))
                        if order.payment_method == "woocommerce_payments",
                           let reference = order.transaction_id, !reference.isEmpty,
                           !references.insert(reference).inserted { throw ProviderError.invalidResponse }
                        guard let payment = try order.payment(utc) else { continue }
                        if window?.contains(payment.received.timeIntervalSince1970) != false { payments.append(payment) }
                    }
                    return orders.count
                case .freemius:
                    let page = try decoder.decode(Freemius.self, from: data)
                    let utc = formatter("yyyy-MM-dd HH:mm:ss")
                    for row in page.payments {
                        try record(row.id)
                        guard positiveID(row.plugin_id), product == nil || product == row.plugin_id else {
                            throw ProviderError.invalidResponse
                        }
                        product = row.plugin_id
                        if let linked = row.bound_payment_id { excluded.insert(linked) }
                        guard let payment = try row.payment(utc) else { continue }
                        guard window?.contains(payment.received.timeIntervalSince1970) != false else {
                            throw ProviderError.invalidResponse
                        }
                        payments.append(payment)
                    }
                    return page.payments.count
                default: throw ProviderError.unsupported
                }
            } catch is DecodingError { throw ProviderError.invalidResponse }
        }

        mutating func record(_ id: String) throws {
            guard positiveID(id), ids.insert(id).inserted else { throw ProviderError.invalidResponse }
            guard ids.count <= PaymentCSV.maxRows else { throw ProviderError.tooMany }
        }

        func batch() throws -> ProviderBatch {
            let eligible = payments.filter { !excluded.contains($0.reference) }
            return ProviderBatch(provider: provider, account: account, payments: eligible, skipped: ids.count - eligible.count)
        }
    }

    private struct Order: Decodable {
        let id: Int64
        let status: String
        let date_paid_gmt, transaction_id, payment_method, total, currency: String?
        let refunds: [Refund]?
        let meta_data: [Meta]?
        struct Refund: Decodable {}
        struct Meta: Decodable {
            let key: String
            let value: String?
            enum CodingKeys: CodingKey { case key, value }
            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                key = try fields.decode(String.self, forKey: .key)
                if ["_wcpay_transaction_fee", "_wcpay_net"].contains(key),
                   var amount = try? fields.decode(Decimal.self, forKey: .value) {
                    value = NSDecimalString(&amount, Locale(identifier: "en_US_POSIX"))
                } else {
                    value = try? fields.decode(String.self, forKey: .value)
                }
            }
        }

        func payment(_ utc: DateFormatter) throws -> ProviderPayment? {
            // WooPayments writes processor fees in major units and may settle in another
            // currency. Order fee_lines are buyer charges, never a substitute for this fee.
            guard ["processing", "completed"].contains(status), payment_method == "woocommerce_payments",
                  refunds?.isEmpty == true, let reference = transaction_id,
                  reference.wholeMatch(of: /[A-Za-z0-9_-]{1,160}/) != nil,
                  let stamp = date_paid_gmt, let date = utc.date(from: stamp), utc.string(from: date) == stamp,
                  let currency, let total, let meta_data else { return nil }
            let metadata = Dictionary(grouping: meta_data, by: \.key)
            func field(_ key: String) -> String? {
                guard let values = metadata[key], values.count == 1 else { return nil }
                return values.first?.value
            }
            guard field("_wcpay_mode") == "prod",
                  field("_wcpay_transaction_fee_currency") == currency,
                  let raw = field("_wcpay_transaction_fee"),
                  let gross = try? Money(exactText: total, currency: currency),
                  gross.currency == currency else { return nil }
            let fee = raw.wholeMatch(of: /0+(\.0+)?/) != nil ? nil : try Money(exactText: raw, currency: currency)
            if metadata["_wcpay_net"] != nil {
                guard let value = field("_wcpay_net"),
                      let net = try? Money(exactText: value, currency: currency),
                      (try? net.amount.addingExactly(fee?.amount ?? 0)) == gross.amount else { return nil }
            }
            return try ProviderPayment(reference: reference, gross: gross, fee: fee, received: date)
        }
    }

    private struct Freemius: Decodable {
        let payments: [Row]
        struct Row: Decodable {
            let id, plugin_id, type: String
            let environment, source: Int
            let refund_reason, bound_payment_id, gateway, currency, created: String?
            let gross, gateway_fee, vat: Decimal?

            func payment(_ utc: DateFormatter) throws -> ProviderPayment? {
                // Freemius gross excludes tax. gateway_fee is not the platform revenue share.
                guard type == "payment", environment == 0, source == 0,
                      refund_reason == nil, bound_payment_id == nil, gateway?.isEmpty == false,
                      vat == 0, let gross, gross > 0, let gateway_fee, gateway_fee >= 0,
                      let currency, ["usd", "eur", "gbp"].contains(currency),
                      let created, let date = utc.date(from: created), utc.string(from: date) == created
                else { return nil }
                let code = currency.uppercased()
                return try ProviderPayment(reference: id, gross: Money(gross, code),
                                           fee: gateway_fee == 0 ? nil : Money(gateway_fee, code), received: date)
            }
        }
    }
}
