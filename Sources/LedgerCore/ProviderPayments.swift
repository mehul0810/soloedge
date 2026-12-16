import Foundation

public enum PaymentProvider: String, CaseIterable, Sendable {
    case paypal = "PayPal", stripe = "Stripe", razorpay = "Razorpay", wise = "Wise"
    case woocommerce = "WooCommerce", freemius = "Freemius"

    public var isCommerce: Bool { self == .woocommerce || self == .freemius }
}

public enum ProviderError: Error, Equatable {
    case credentials, permission, invalidResponse, unsupported, tooMany, invalidLabel, invalidStatement, unavailable
}

public enum ProviderSettings {
    public static func validate(_ data: Data) throws {
        guard data.count <= 4096 else { throw ProviderError.invalidLabel }
        for (key, label) in try JSONDecoder().decode([String: String].self, from: data) {
            guard PaymentProvider(rawValue: key)?.isCommerce == false, valid(label) else { throw ProviderError.invalidLabel }
        }
    }

    public static func valid(_ label: String) -> Bool {
        !["sk_live_", "sk_test_", "rk_live_", "rk_test_", "rzp_live_", "rzp_test_"].contains(where: label.hasPrefix)
        && !label.isEmpty && label.count <= 40 && label.trimmingCharacters(in: .whitespaces) == label &&
        label.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-")).contains($0) }
    }
}

public struct ProviderPayment: Sendable {
    public let reference: String
    public let gross: Money
    public let fee: Money?
    public let received: Date

    init(reference: String, gross: Money, fee: Money?, received: Date) throws {
        guard !reference.isEmpty, reference.utf8.count <= 160,
              reference == reference.trimmingCharacters(in: .whitespacesAndNewlines),
              reference.rangeOfCharacter(from: .controlCharacters) == nil,
              fee.map({ $0.currency == gross.currency && $0.amount <= gross.amount }) ?? true
        else { throw ProviderError.invalidStatement }
        self.reference = reference
        self.gross = gross
        self.fee = fee
        self.received = received
    }
}

public struct ProviderBatch: Sendable {
    public let provider: PaymentProvider
    public let account: String
    public let payments: [ProviderPayment]
    public let skipped: Int

    public static let header = "reference,gross,fee,currency,received_on"

    /// A common statement layout for providers without reporting access.
    public static func statement(_ data: Data, provider: PaymentProvider, account: String,
                                 zone: TimeZone) throws -> Self {
        guard ProviderSettings.valid(account) else { throw ProviderError.invalidLabel }
        guard data.count <= PaymentCSV.maxBytes, var text = String(data: data, encoding: .utf8) else {
            throw ProviderError.invalidStatement
        }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let rows = try PaymentCSV.records(in: text)
        guard rows.first == header.split(separator: ",").map(String.init) else { throw ProviderError.invalidStatement }
        let payments = try rows.dropFirst().map { row -> ProviderPayment in
            guard row.count == 5, let date = PaymentCSV.localDate(row[4], timeZone: zone) else {
                throw ProviderError.invalidStatement
            }
            let gross = try Money(exactText: row[1], currency: row[3])
            let zeroFee = row[2].wholeMatch(of: /0+(\.0+)?/) != nil
            let fee = row[2].isEmpty || zeroFee ? nil : try Money(exactText: row[2], currency: row[3])
            return try ProviderPayment(reference: row[0], gross: gross, fee: fee, received: date)
        }
        return Self(provider: provider, account: account, payments: payments, skipped: 0)
    }

    public enum Match: Equatable, Sendable {
        case recorded, conflict, unmatched, suggested(UUID)
    }

    /// Storefront and gateway reports can refer to the same payment under different IDs.
    /// A same-day collision is a review signal, never proof of a duplicate.
    public func otherSourceWarnings(in snapshot: LedgerSnapshot, zone: TimeZone) -> Set<Int> {
        struct Fingerprint: Hashable {
            let day: Date
            let currency: String
            let amount: Decimal
        }
        let calendar = AccountingCalendar.calendar(in: zone)
        func fingerprint(_ date: Date, _ money: Money) -> Fingerprint {
            Fingerprint(day: calendar.startOfDay(for: date), currency: money.currency, amount: money.amount)
        }
        let other = snapshot.receipts.filter {
            $0.reference.source.platform != provider.rawValue || $0.reference.source.account != account ||
            $0.reference.source.kind != .intermediary
        }
        let keys = Set(other.map { fingerprint($0.receivedAt, $0.gross) })
        return Set(payments.indices.filter { keys.contains(fingerprint(payments[$0].received, payments[$0].gross)) })
    }

    /// Deduct manual matches as the user allocates a batch. The final preview
    /// independently checks each selected payment against the current snapshot.
    public func remainingBalances(in snapshot: LedgerSnapshot, selected: [Int: UUID] = [:]) throws -> [UUID: Decimal] {
        var unpaid = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0.adjustedAmount) })
        for receipt in snapshot.receipts {
            unpaid[receipt.invoiceID] = try unpaid[receipt.invoiceID, default: 0].subtractingExactly(receipt.gross.amount)
        }
        guard !selected.isEmpty else { return unpaid }
        let invoices = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0) })
        for index in selected.keys.sorted() {
            guard payments.indices.contains(index), let id = selected[index], let invoice = invoices[id],
                  !invoice.isDraft, invoice.total.currency == payments[index].gross.currency,
                  invoice.issued <= payments[index].received, let prior = unpaid[id],
                  prior >= payments[index].gross.amount else { throw PaymentCSVError.invalidRows }
            unpaid[id] = try prior.subtractingExactly(payments[index].gross.amount)
        }
        return unpaid
    }

    /// Only suggest a single exact outstanding balance. Always require an explicit
    /// selection before importing, even if only one invoice matches.
    public func matches(in snapshot: LedgerSnapshot, zone: TimeZone, selected: [Int: UUID] = [:]) throws -> [Match] {
        let source = try PaymentSource(platform: provider.rawValue, account: account, kind: .intermediary)
        let known = Dictionary(uniqueKeysWithValues: snapshot.receipts.map { ($0.reference, $0) })
        let reversed = snapshot.reversedPayments
        let calendar = AccountingCalendar.calendar(in: zone)
        let unpaid = try remainingBalances(in: snapshot, selected: selected)
        struct Balance: Hashable {
            let amount: Decimal
            let currency: String
        }
        let candidates = Dictionary(grouping: snapshot.invoices.filter { !$0.isDraft }) {
            Balance(amount: unpaid[$0.id, default: 0], currency: $0.total.currency)
        }
        let counts = Dictionary(grouping: payments, by: \.reference)
        let gateway = GatewayReferences(snapshot)
        return try payments.map { item in
            let key = try TransactionReference(source: source, externalID: item.reference)
            guard !reversed.contains(key), counts[item.reference]?.count == 1 else { return .conflict }
            if let saved = known[key] {
                return saved.gross == item.gross && saved.fee == item.fee &&
                    calendar.isDate(saved.receivedAt, inSameDayAs: item.received) ? .recorded : .conflict
            }
            guard !gateway.conflicts(with: key) else { return .conflict }
            let exact = candidates[Balance(amount: item.gross.amount, currency: item.gross.currency)] ?? []
            guard exact.count == 1, let invoice = exact.first, invoice.issued <= item.received else { return .unmatched }
            return .suggested(invoice.id)
        }
    }

    public func preview(selected: [Int: UUID], in snapshot: LedgerSnapshot, zone: TimeZone) throws -> PaymentImportPreview {
        let statuses = try matches(in: snapshot, zone: zone)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = AccountingCalendar.calendar(in: zone)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        var lines = [PaymentCSV.header]
        var instants: [Date] = []
        for index in selected.keys.sorted() {
            guard payments.indices.contains(index), let invoice = selected[index],
                  statuses[index] != .conflict, statuses[index] != .recorded else {
                throw PaymentCSVError.invalidRows
            }
            let item = payments[index]
            instants.append(item.received)
            let fields = ["platform", provider.rawValue, account, item.reference, invoice.uuidString,
                          item.gross.decimalText, item.fee?.decimalText ?? "", item.gross.currency,
                          formatter.string(from: item.received)]
            lines.append(fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
        }
        return try PaymentCSV.preview(Data(lines.joined(separator: "\n").utf8), in: snapshot, timeZone: zone, instants: instants)
    }
}

/// A WooPayments order may carry the same gateway ID as a processor report.
/// Preserve normal per-account reference scoping for unrelated platforms.
struct GatewayReferences {
    private var store = Set<String>()
    private var other = Set<String>()

    init(_ snapshot: LedgerSnapshot) {
        for receipt in snapshot.receipts { insert(receipt.reference) }
        for reference in snapshot.reversedPayments { insert(reference) }
    }

    private func storefront(_ reference: TransactionReference) -> Bool {
        reference.source.platform.caseInsensitiveCompare(PaymentProvider.woocommerce.rawValue) == .orderedSame
    }

    mutating func insert(_ reference: TransactionReference) {
        guard reference.source.kind == .intermediary else { return }
        if storefront(reference) { store.insert(reference.externalID) }
        else { other.insert(reference.externalID) }
    }

    func conflicts(with reference: TransactionReference) -> Bool {
        guard reference.source.kind == .intermediary else { return false }
        return store.contains(reference.externalID) || (storefront(reference) && other.contains(reference.externalID))
    }
}
