import Foundation

public enum InvoiceWorkspaceError: Error, Equatable {
    case emptyName
    case invalidProject
    case invoiceNotFound
    case invoiceAlreadyIssued
    case invoiceNotIssued
}

public struct ClientCompany: Codable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let details: ClientDetails?

    init(id: UUID = UUID(), name: String, details: ClientDetails? = nil) throws {
        self.id = id
        self.details = details?.normalized
        guard self.details?.validationIssue == nil else { throw InvoiceWorkspaceError.invalidProject }
        self.name = try Self.validatedName(name)
    }

    private enum CodingKeys: String, CodingKey { case id, name, details }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      name: values.decode(String.self, forKey: .name),
                      details: values.decodeIfPresent(ClientDetails.self, forKey: .details))
    }

    fileprivate static func validatedName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw InvoiceWorkspaceError.emptyName }
        return name
    }
}

public struct ClientProject: Codable, Identifiable, Sendable {
    public let id: UUID
    public let companyID: UUID
    public let name: String
    public let details: ProjectDetails?

    init(id: UUID = UUID(), companyID: UUID, name: String, details: ProjectDetails? = nil) throws {
        self.id = id
        self.details = details?.normalized
        guard self.details?.validationIssue == nil else { throw InvoiceWorkspaceError.invalidProject }
        self.companyID = companyID
        self.name = try ClientCompany.validatedName(name)
    }

    private enum CodingKeys: String, CodingKey { case id, companyID, name, details }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      companyID: values.decode(UUID.self, forKey: .companyID),
                      name: values.decode(String.self, forKey: .name),
                      details: values.decodeIfPresent(ProjectDetails.self, forKey: .details))
    }
}

/// The app owns one workspace and serializes mutations. A failed write leaves
/// both its in-memory view and the previous on-disk snapshot intact.
public struct InvoiceWorkspace {
    public private(set) var snapshot: LedgerSnapshot
    private let store: LedgerFileStore
    private var revision: LedgerRevision

    public init(store: LedgerFileStore) throws {
        self.store = store
        let read = try store.readForUpdate()
        self.snapshot = read.snapshot
        self.revision = read.revision
    }

    @discardableResult
    public mutating func addCompany(name: String, details: ClientDetails? = nil) throws -> ClientCompany {
        let company = try ClientCompany(name: name, details: details)
        try save(companies: snapshot.companies + [company], projects: snapshot.projects, invoices: snapshot.invoices)
        return company
    }

    @discardableResult
    public mutating func addProject(name: String, companyID: UUID, details: ProjectDetails? = nil) throws -> ClientProject {
        let project = try ClientProject(companyID: companyID, name: name, details: details)
        try save(companies: snapshot.companies, projects: snapshot.projects + [project], invoices: snapshot.invoices)
        return project
    }

    @discardableResult
    public mutating func addDraft(projectID: UUID, amount: String, currency: String,
                                  issued: Date, due: Date) throws -> Invoice {
        guard let project = snapshot.projects.first(where: { $0.id == projectID }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        return try saveDraft(project: project, total: Money(exactText: amount, currency: currency),
                             issued: issued, due: due, lines: [])
    }

    @discardableResult
    public mutating func addDraft(projectID: UUID, lines: [InvoiceLine], issued: Date, due: Date) throws -> Invoice {
        guard let project = snapshot.projects.first(where: { $0.id == projectID }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        return try saveDraft(project: project, total: InvoiceLine.total(for: lines),
                             issued: issued, due: due, lines: lines)
    }

    private mutating func saveDraft(project: ClientProject, total: Money, issued: Date,
                                    due: Date, lines: [InvoiceLine]) throws -> Invoice {
        let invoice = try Invoice(id: UUID(), companyID: project.companyID, projectID: project.id,
                                  total: total, issued: issued, due: due, isDraft: true, lines: lines)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices + [invoice])
        return invoice
    }

    /// Legacy reporting drafts retain their unnumbered behavior. A billing draft
    /// uses the next invoice number. The interactive editor calls issue explicitly.
    @discardableResult
    public mutating func markIssued(invoiceID: UUID) throws -> Invoice {
        guard let index = snapshot.invoices.firstIndex(where: { $0.id == invoiceID }) else {
            throw InvoiceWorkspaceError.invoiceNotFound
        }
        let draft = snapshot.invoices[index]
        if draft.details != nil {
            return try issue(invoiceID: invoiceID, number: snapshot.nextInvoiceNumber)
        }
        guard draft.isDraft else { throw InvoiceWorkspaceError.invoiceAlreadyIssued }
        let invoice = try Invoice(id: draft.id, companyID: draft.companyID, projectID: draft.projectID,
                                  total: draft.total, issued: draft.issued, due: draft.due, lines: draft.lines)
        var invoices = snapshot.invoices
        invoices[index] = invoice
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: invoices)
        return invoice
    }

    /// Records money already received in the invoice currency. No bank is
    /// contacted. The reference is generated locally; no fees or FX are inferred.
    @discardableResult
    public mutating func recordBankPayment(invoiceID: UUID, amount: String, receivedAt: Date) throws -> ClientReceipt {
        try recordBankPayment(invoiceID: invoiceID, amount: amount, receivedAt: receivedAt, reference: "")
    }

    @discardableResult
    public mutating func recordBankPayment(invoiceID: UUID, amount: String, receivedAt: Date,
                                           reference: String) throws -> ClientReceipt {
        let bankID = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let invoice = snapshot.invoices.first(where: { $0.id == invoiceID }) else {
            throw InvoiceWorkspaceError.invoiceNotFound
        }
        guard !invoice.isDraft else { throw InvoiceWorkspaceError.invoiceNotIssued }
        let source = try PaymentSource(platform: "Manual bank payment", account: "Local entry", kind: .directBank)
        let receipt = try ClientReceipt(reference: TransactionReference(source: source, externalID: bankID.isEmpty ? UUID().uuidString : bankID),
                                        invoiceID: invoice.id, gross: Money(exactText: amount, currency: invoice.total.currency),
                                        receivedAt: receivedAt)
        // Snapshot validation applies the existing issued-date and overpayment checks.
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 receipts: snapshot.receipts + [receipt])
        return receipt
    }

    /// Records an invoice receipt before a payment platform deposits it in the bank.
    @discardableResult
    public mutating func recordPlatformPayment(invoiceID: UUID, platform: String, account: String,
                                               reference: String, gross: String, fee: String = "",
                                               receivedAt: Date) throws -> ClientReceipt {
        guard let invoice = snapshot.invoices.first(where: { $0.id == invoiceID }) else {
            throw InvoiceWorkspaceError.invoiceNotFound
        }
        guard !invoice.isDraft else { throw InvoiceWorkspaceError.invoiceNotIssued }
        let source = try PaymentSource(platform: platform.trimmingCharacters(in: .whitespacesAndNewlines),
                                       account: account.trimmingCharacters(in: .whitespacesAndNewlines),
                                       kind: .intermediary)
        let currency = invoice.total.currency
        let feeText = fee.trimmingCharacters(in: .whitespacesAndNewlines)
        let receipt = try ClientReceipt(reference: TransactionReference(source: source, externalID: reference),
                                        invoiceID: invoice.id, gross: Money(exactText: gross, currency: currency),
                                        fee: feeText.isEmpty ? nil : Money(exactText: feeText, currency: currency),
                                        receivedAt: receivedAt)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 receipts: snapshot.receipts + [receipt])
        return receipt
    }

    /// Takes the bank's actual deposit amount and currency, never an inferred FX rate.
    @discardableResult
    public mutating func recordPlatformSettlement(source: PaymentSource, reference: String,
                                                  receiptReferences: Set<TransactionReference>, bankAmount: String,
                                                  bankCurrency: String, depositedAt: Date) throws -> BankPayout {
        let payout = try BankPayout(reference: TransactionReference(source: source, externalID: reference),
                                    receiptReferences: receiptReferences,
                                    bankAmount: Money(exactText: bankAmount, currency: bankCurrency),
                                    depositedAt: depositedAt)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 payouts: snapshot.payouts + [payout])
        return payout
    }

    @discardableResult
    public mutating func recordExpense(amount: String, currency: String, date: Date,
                                      memo: String = "") throws -> Expense {
        try recordExpense(amount: amount, currency: currency, date: date, memo: memo,
                          category: nil, cadence: nil, receipt: nil)
    }

    /// Records a run-rate input only. It does not create an invoice, a receipt,
    /// or a payment schedule. An end date is the first day it is inactive.
    @discardableResult
    public mutating func addRetainer(projectID: UUID, amountPerTerm: String, currency: String,
                                     monthsPerTerm: Int, startsAt: Date, endsAt: Date? = nil) throws -> Retainer {
        guard snapshot.projects.contains(where: { $0.id == projectID }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        let retainer = try Retainer(id: UUID(), amountPerTerm: Money(exactText: amountPerTerm, currency: currency),
                                    monthsPerTerm: monthsPerTerm, startsAt: startsAt, endsAt: endsAt,
                                    projectID: projectID)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 retainers: snapshot.retainers + [retainer])
        return retainer
    }

    /// Call only after explicit confirmation of the displayed preview. If a
    /// manual payment changed the ledger in the meantime, preview it again.
    @discardableResult
    public mutating func commitPaymentImport(_ preview: PaymentImportPreview) throws -> Int {
        try commitPaymentImport(preview, confirmingPossibleDuplicates: false)
    }

    @discardableResult
    public mutating func commitPaymentImport(_ preview: PaymentImportPreview,
                                             confirmingPossibleDuplicates: Bool) throws -> Int {
        guard preview.possibleDuplicates.isEmpty || confirmingPossibleDuplicates else {
            throw PaymentCSVError.invalidRows
        }
        guard !preview.hasErrors else { throw PaymentCSVError.invalidRows }
        guard preview.originalReceipts == snapshot.receipts else { throw PaymentCSVError.stalePreview }
        let additions = preview.additions
        guard !additions.isEmpty else { return 0 }
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 receipts: snapshot.receipts + additions)
        return additions.count
    }

    /// Check the current file before exporting a final copy from a long-lived window.
    public func requireActiveInvoice(_ invoice: Invoice) throws {
        guard !invoice.isDraft, invoice.number != nil,
              try store.load().invoices.contains(invoice) else { throw LedgerStorageError.staleWorkspace }
    }

    public var canRestoreBackup: Bool { snapshot.isEmpty && !store.hasSavedLedger }

    public func saveBackup(to destination: URL) throws { try store.saveBackup(to: destination) }

    public mutating func restoreBackup(_ preview: LedgerBackupPreview) throws {
        guard canRestoreBackup else { throw LedgerStorageError.destinationExists }
        revision = try store.restore(preview)
        snapshot = preview.records
    }

    mutating func save(companies: [ClientCompany], projects: [ClientProject], invoices: [Invoice],
                               receipts: [ClientReceipt]? = nil, expenses: [Expense]? = nil,
                               retainers: [Retainer]? = nil, payouts: [BankPayout]? = nil,
                               corrections: [Correction]? = nil, attachment: ExpenseReceipt? = nil) throws {
        let updated = try LedgerSnapshot(invoices: invoices, receipts: receipts ?? snapshot.receipts,
                                         payouts: payouts ?? snapshot.payouts, expenses: expenses ?? snapshot.expenses,
                                         retainers: retainers ?? snapshot.retainers, companies: companies, projects: projects,
                                         corrections: corrections ?? snapshot.corrections,
                                         expenseReceipts: snapshot.expenseReceipts + (attachment.map { [$0] } ?? []))
        revision = try store.save(updated, replacing: revision)
        snapshot = updated
    }
}

extension Money {
    /// Plain decimal entry, with no separators or exponent. Extra fractional
    /// zeros are harmless; values whose precision cannot be represented are rejected.
    public init(exactText: String, currency: String) throws {
        let text = exactText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
        }) else { throw LedgerError.invalidMoney }
        let integer = parts[0].drop(while: { $0 == "0" })
        let fraction = parts.count == 2 ? String(parts[1].reversed().drop(while: { $0 == "0" }).reversed()) : ""
        let normalized = (integer.isEmpty ? "0" : String(integer)) + (fraction.isEmpty ? "" : "." + String(fraction))
        let locale = Locale(identifier: "en_US_POSIX")
        guard var amount = Decimal(string: normalized, locale: locale),
              NSDecimalString(&amount, locale) == normalized else { throw LedgerError.invalidMoney }
        try self.init(amount, currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    public var decimalText: String {
        var value = amount
        return NSDecimalString(&value, Locale(identifier: "en_US_POSIX"))
    }
}
