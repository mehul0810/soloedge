/// A validated backup. Preview exposes only the format and record counts;
/// the existing ledger does not change until an explicit new-file restore.
public struct LedgerBackupPreview: Sendable {
    public let version: Int
    let records: LedgerSnapshot

    public var companies: Int { records.companies.count }
    public var projects: Int { records.projects.count }
    public var invoices: Int { records.invoices.count }
    public var receipts: Int { records.receipts.count }
    public var payouts: Int { records.payouts.count }
    public var expenseReceipts: Int { records.expenseReceipts.count }
    public var expenses: Int { records.expenses.count }
    public var corrections: Int { records.corrections.count }
    public var retainers: Int { records.retainers.count }
}
