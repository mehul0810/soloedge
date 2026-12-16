import Foundation

extension LedgerSnapshot {
    /// The dashboard excludes invoices due today, but includes payments recorded today.
    /// Historical months use the same exclusive boundary for both.
    public func overdueInvoices(before cutoff: Date, paidThroughExclusive end: Date, currency: String) -> [Invoice] {
        var paid = [UUID: Decimal]()
        for receipt in receipts where receipt.receivedAt < end && receipt.gross.currency == currency {
            paid[receipt.invoiceID, default: 0] += receipt.gross.amount
        }
        return invoices.filter {
            !$0.isDraft && $0.total.currency == currency && $0.due < cutoff &&
                paid[$0.id, default: 0] < $0.adjustedAmount(before: end)
        }
    }
}
