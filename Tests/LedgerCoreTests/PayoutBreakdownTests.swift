import Foundation
import LedgerCore
import Testing

@Test func settlementBreakdownUsesNetProceedsAndSeparatesCurrencies() throws {
    let platform = try PaymentSource(platform: "Demo", account: "Main", kind: .intermediary)
    let other = try PaymentSource(platform: "Demo", account: "Other", kind: .intermediary)
    let direct = try PaymentSource(platform: "Demo", account: "Main", kind: .directBank)
    func receipt(_ id: String, _ source: PaymentSource, _ code: String, _ amount: Decimal,
                 _ fee: Decimal, _ time: TimeInterval) throws -> ClientReceipt {
        try ClientReceipt(reference: TransactionReference(source: source, externalID: id), invoiceID: UUID(),
                          gross: Money(amount, code), fee: Money(fee, code), receivedAt: Date(timeIntervalSince1970: time))
    }
    let a = try receipt("a", platform, "USD", 100.25, Decimal(string: "2.05")!, 43200)
    let b = try receipt("b", platform, "USD", 200.25, Decimal(string: "3.45")!, 10)
    let totals = try PayoutBreakdown(receipts: [b, a])
    #expect(totals.gross == 300.5 && totals.fees == 5.5 && totals.net == 295)
    #expect(totals.latestReceipt == a.receivedAt)
    let calendar = AccountingCalendar.calendar(in: .gmt)
    #expect(totals.depositDate(on: Date(timeIntervalSince1970: 0), calendar: calendar) == a.receivedAt)
    #expect(totals.depositDate(on: Date(timeIntervalSince1970: -1), calendar: calendar) == nil)
    #expect(try totals.difference(for: Money(295, "USD")) == 0)
    #expect(try totals.difference(for: Money(Decimal(string: "294.99")!, "USD")) == Decimal(string: "-0.01")!)
    #expect(try totals.difference(for: Money(296, "USD")) == 1)
    #expect(try totals.effectiveRate(for: Money(295, "USD")) == nil)
    let deposit = try Money(Decimal(string: "24442.55")!, "INR")
    #expect(try totals.difference(for: deposit) == nil)
    #expect(totals.effectiveRate(for: deposit) == deposit.amount / 295)
    for incompatible in [[], [a, a], [a, try receipt("c", other, "USD", 5, 1, 10)],
                         [a, try receipt("d", platform, "INR", 5, 1, 10)],
                         [try receipt("e", direct, "USD", 5, 1, 10)],
                         [try receipt("f", platform, "USD", 5, 5, 10)]] {
        #expect(throws: ReconciliationError.invalidPayout) { try PayoutBreakdown(receipts: incompatible) }
    }
}
