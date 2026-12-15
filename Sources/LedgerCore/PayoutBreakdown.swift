import Foundation

/// The bank side remains explicit. Derived rates are for display only.
public struct PayoutBreakdown: Sendable {
    public let source: PaymentSource
    public let currency: String
    public let gross: Decimal
    public let fees: Decimal
    public let net: Decimal
    public let latestReceipt: Date

    public init(receipts: [ClientReceipt]) throws {
        guard let first = receipts.first, first.reference.source.kind == .intermediary,
              Set(receipts.map(\.reference)).count == receipts.count else { throw ReconciliationError.invalidPayout }
        source = first.reference.source
        currency = first.gross.currency
        var gross = Decimal.zero, fees = Decimal.zero, net = Decimal.zero
        var latest = first.receivedAt
        // The ledger validates a single account in external-reference order.
        for receipt in receipts.sorted(by: { $0.reference.externalID < $1.reference.externalID }) {
            guard receipt.reference.source == source, receipt.gross.currency == currency else {
                throw ReconciliationError.invalidPayout
            }
            try gross.accumulate(receipt.gross.amount)
            try fees.accumulate(receipt.fee?.amount ?? 0)
            try net.accumulate(receipt.net)
            latest = max(latest, receipt.receivedAt)
        }
        guard net > 0 else { throw ReconciliationError.invalidPayout }
        self.gross = gross
        self.fees = fees
        self.net = net
        latestReceipt = latest
    }

    /// Date pickers specify an accounting day. Preserve intraday ordering for the same day.
    public func depositDate(on date: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: date)
        guard day >= calendar.startOfDay(for: latestReceipt) else { return nil }
        return max(day, latestReceipt)
    }

    /// Positive means the bank amount exceeds expected net. Different currencies cannot be subtracted.
    public func difference(for deposit: Money) throws -> Decimal? {
        guard deposit.currency == currency else { return nil }
        return try deposit.amount.subtractingExactly(net)
    }

    /// Units of the bank currency received for each net source unit, including any conversion costs.
    public func effectiveRate(for deposit: Money) -> Decimal? {
        guard deposit.currency != currency else { return nil }
        let rate = deposit.amount / net
        return !rate.isNaN && rate > 0 ? rate : nil
    }
}
