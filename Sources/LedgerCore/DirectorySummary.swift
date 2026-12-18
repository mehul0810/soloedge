import Foundation

/// Lifetime figures in invoice currency. A receipt counts at gross value, not bank settlement.
public struct DirectorySummary: Sendable {
    public struct Amounts: Sendable {
        public fileprivate(set) var billed: Decimal = 0
        public fileprivate(set) var collected: Decimal = 0
        public fileprivate(set) var expenses: Decimal = 0
        public fileprivate(set) var billedLessExpenses: Decimal = 0
        public fileprivate(set) var outstanding: Decimal = 0
    }

    public let invoices: [UUID: [Invoice]]
    public let totals: [UUID: [String: Amounts]]

    public init(snapshot: LedgerSnapshot, clients: Bool) throws {
        var grouped: [UUID: [Invoice]] = [:]
        var amounts: [UUID: [String: Amounts]] = [:]
        var owners: [UUID: UUID] = [:]
        for invoice in snapshot.invoices {
            let owner = clients ? invoice.companyID : invoice.projectID
            grouped[owner, default: []].append(invoice)
            if invoice.isDraft { continue }
            owners[invoice.id] = owner
            let currency = invoice.total.currency
            let amount = invoice.adjustedAmount(before: nil)
            try amounts[owner, default: [:]][currency, default: Amounts()].billed.accumulate(amount)
        }
        for receipt in snapshot.receipts {
            guard let owner = owners[receipt.invoiceID] else { continue }
            try amounts[owner, default: [:]][receipt.gross.currency, default: Amounts()].collected.accumulate(receipt.gross.amount)
        }
        let companies = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0.companyID) })
        for expense in snapshot.expenses {
            guard let project = expense.projectID, let company = companies[project] else { continue }
            let owner = clients ? company : project
            try amounts[owner, default: [:]][expense.money.currency, default: Amounts()].expenses.accumulate(expense.money.amount)
        }
        for owner in Array(amounts.keys) {
            let balances = amounts[owner] ?? [:]
            for (currency, balance) in balances {
                amounts[owner]?[currency]?.billedLessExpenses = try balance.billed.subtractingExactly(balance.expenses)
                amounts[owner]?[currency]?.outstanding = try balance.billed.subtractingExactly(balance.collected)
            }
        }
        invoices = grouped.mapValues { $0.sorted { $0.issued > $1.issued } }
        totals = amounts
    }
}
