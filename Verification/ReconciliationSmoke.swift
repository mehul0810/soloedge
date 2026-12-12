import Foundation

@main struct ReconciliationSmoke {
    static func main() throws {
        let format = ISO8601DateFormatter()
        func date(_ day: String) -> Date { format.date(from: day + "T00:00:00+05:30")! }
        let india = TimeZone(identifier: "Asia/Kolkata")!
        let platform = try PaymentSource(platform: "Example platform", account: "sandbox", kind: .intermediary)
        let bank = try PaymentSource(platform: "Example bank", account: "sandbox", kind: .directBank)
        func ref(_ source: PaymentSource, _ id: String) throws -> TransactionReference {
            try TransactionReference(source: source, externalID: id)
        }
        let client = UUID(), project = UUID()
        func invoice(_ id: UUID, _ amount: Decimal, _ currency: String) throws -> Invoice {
            try Invoice(id: id, companyID: client, projectID: project, total: Money(amount, currency),
                        issued: date("2026-12-20"), due: date("2027-01-05"))
        }
        let a = UUID(), b = UUID(), c = UUID(), oneOff = UUID()
        let invoices = try [invoice(a, 1000, "USD"), invoice(b, 250, "USD"),
                            invoice(c, 5000, "INR"), invoice(oneOff, 3000, "USD")]
        let receipts = try [
            ClientReceipt(reference: ref(platform, "P1"), invoiceID: a, gross: Money(400, "USD"),
                          fee: Money(15, "USD"), receivedAt: date("2026-12-31")),
            ClientReceipt(reference: ref(platform, "P2"), invoiceID: b, gross: Money(250, "USD"),
                          fee: Money(5, "USD"), receivedAt: date("2026-12-31")),
            ClientReceipt(reference: ref(bank, "B1"), invoiceID: c, gross: Money(5000, "INR"),
                          receivedAt: date("2026-12-31")),
        ]
        let references = Set(receipts.prefix(2).map(\.reference))
        let payout = try BankPayout(reference: ref(platform, "BUNDLE1"), receiptReferences: references,
                                    bankAmount: Money(53550, "INR"), depositedAt: date("2027-01-02"))
        let contract = try Retainer(id: UUID(), amountPerTerm: Money(12000, "USD"), monthsPerTerm: 12,
                                    startsAt: date("2026-12-15"), endsAt: date("2027-02-01"))
        func ledger(_ payments: [ClientReceipt], _ settlements: [BankPayout]) throws -> ReconciledLedger {
            try ReconciledLedger(invoices: invoices, receipts: payments, payouts: settlements, retainers: [contract])
        }
        let model = try ledger(receipts + receipts, [payout, payout])
        let dec = try model.report(ReportPeriod.month.interval(containing: date("2026-12-23"), in: india))
        precondition(dec.invoiceTotals["USD"]?.invoiced == 4250)
        precondition(dec.invoiceTotals["USD"]?.received == 650 && dec.invoiceTotals["USD"]?.outstanding == 3600)
        precondition(dec.fees == ["USD": 20] && dec.pendingPayouts == ["USD": 630])
        precondition(dec.bankDeposits == ["INR": 5000] && dec.closingMRR == ["USD": 1000])
        let jan = try model.report(ReportPeriod.month.interval(containing: date("2027-01-23"), in: india))
        precondition(jan.bankDeposits == ["INR": 53550] && jan.fees.isEmpty && jan.pendingPayouts.isEmpty)
        precondition(jan.invoiceTotals["USD"]?.received == 0 && jan.invoiceTotals["USD"]?.overdue == 3600)
        precondition(jan.closingMRR == ["USD": 1000])
        let fiscal = try ReportPeriod.year.interval(containing: date("2027-01-02"), in: india)
        let quarter = try ReportPeriod.quarter.interval(containing: date("2027-01-02"), in: india)
        precondition(fiscal.start == date("2026-04-01") && fiscal.end == date("2027-04-01"))
        precondition(quarter.start == date("2027-01-01") && quarter.end == date("2027-04-01"))
        let year = try model.report(fiscal)
        precondition(year.bankDeposits == ["INR": 58550] && year.fees == ["USD": 20])
        precondition(year.closingMRR.isEmpty)
        let calendarYear = try ReportPeriod.year.interval(containing: date("2026-12-01"), in: india,
                                                         fiscalYearStartMonth: 1)
        let yearClose = try model.report(calendarYear)
        precondition(yearClose.closingMRR == ["USD": 1000] && yearClose.bankDeposits == ["INR": 5000])

        let conflicting = try ClientReceipt(reference: receipts[0].reference, invoiceID: a,
                                            gross: Money(401, "USD"), receivedAt: receipts[0].receivedAt)
        do {
            _ = try ledger(receipts + [conflicting], [payout])
            preconditionFailure("Accepted a changed row under an existing reference")
        } catch ReconciliationError.conflictingReference {}
        let secondPayout = try BankPayout(reference: ref(platform, "BUNDLE2"), receiptReferences: references,
                                          bankAmount: payout.bankAmount, depositedAt: payout.depositedAt)
        do {
            _ = try ledger(receipts, [payout, secondPayout])
            preconditionFailure("Accepted the same receipts in two separate deposits")
        } catch ReconciliationError.alreadySettled {}
        let wrongAmount = try BankPayout(reference: ref(platform, "BUNDLE3"), receiptReferences: references,
                                          bankAmount: Money(631, "USD"), depositedAt: payout.depositedAt)
        do {
            _ = try ledger(receipts, [wrongAmount])
            preconditionFailure("Accepted a same-currency payout with an unexplained amount")
        } catch ReconciliationError.invalidPayout {}
        let noMatch = BankPayout(reference: payout.reference, receiptReferences: [],
                                 bankAmount: payout.bankAmount, depositedAt: payout.depositedAt)
        do {
            _ = try ledger(receipts, [noMatch])
            preconditionFailure("Silently accepted an unmatched deposit as reconciled")
        } catch ReconciliationError.invalidPayout {}
        print("Reconciliation smoke passed: ID replay, bundled cross-month USD to INR payout, direct INR, fees, monthly/quarterly/fiscal boundaries, closing MRR, and four negative controls.")
    }
}
