import Foundation

/// Active arrays hold the corrected view. Prior versions live only in history.
public enum LedgerEntry: Codable, Sendable, Equatable {
    case invoice(Invoice)
    case receipt(ClientReceipt)
    case payout(BankPayout)
    case expense(Expense)
    case retainer(Retainer)

    fileprivate func validate(replacement: LedgerEntry?) throws {
        guard let replacement else { return }
        guard self != replacement else { throw BillingError.unchanged }
        switch (self, replacement) {
        case let (.invoice(old), .invoice(new)):
            guard !old.isDraft, new.isDraft, old.id != new.id, old.projectID == new.projectID,
                  old.companyID == new.companyID, old.billingCycle == new.billingCycle else { throw BillingError.invalidCorrection }
        case let (.receipt(old), .receipt(new)):
            guard old.reference == new.reference, old.invoiceID == new.invoiceID,
                  new.reference.source.kind != .directBank || new.fee == nil else { throw BillingError.invalidCorrection }
        case let (.payout(old), .payout(new)):
            guard old.reference == new.reference, old.receiptReferences == new.receiptReferences else {
                throw BillingError.invalidCorrection
            }
        case let (.expense(old), .expense(new)):
            guard old.id == new.id, old.schedule?.series == new.schedule?.series,
                  old.schedule?.index == new.schedule?.index else { throw BillingError.invalidCorrection }
        case let (.retainer(old), .retainer(new)):
            guard old.id == new.id, old.projectID == new.projectID else { throw BillingError.invalidCorrection }
        default: throw BillingError.invalidCorrection
        }
    }
}

public struct Correction: Codable, Sendable, Identifiable {
    public let id: UUID
    public let original: LedgerEntry
    public let replacement: LedgerEntry?
    public let reason: String
    public let date: Date
}

extension LedgerSnapshot {
    public var requiresGSTFormat: Bool {
        expenses.contains { $0.includedGST != nil } ||
        invoices.contains { $0.details?.gst != nil || $0.details?.logo != nil } || corrections.contains { change in
            if case .expense(let item) = change.original, item.includedGST != nil { return true }
            if case .expense(let item) = change.replacement, item.includedGST != nil { return true }
            if case .invoice(let item) = change.original, item.details?.gst != nil || item.details?.logo != nil { return true }
            if case .invoice(let item) = change.replacement, item.details?.gst != nil || item.details?.logo != nil { return true }
            return false
        }
    }

    public var requiresBillingFormat: Bool {
        requiresExpenseFormat || !corrections.isEmpty || invoices.contains { $0.details != nil || $0.number != nil }
    }

    private var archivedInvoices: [Invoice] {
        corrections.compactMap { if case .invoice(let item) = $0.original { item } else { nil } }
    }

    var reversedPayments: Set<TransactionReference> {
        Set(corrections.compactMap {
            if case .receipt(let r) = $0.original, $0.replacement == nil { r.reference } else { nil }
        })
    }

    private var reservedNumbers: [String] {
        let all = invoices + archivedInvoices
        return all.compactMap { $0.number?.uppercased() } + all.flatMap { $0.gstNotes.map { $0.number.uppercased() } }
    }

    public var nextInvoiceNumber: String {
        let numbers = Set(reservedNumbers)
        let maximum = numbers.compactMap { number -> Int? in
            guard number.hasPrefix("INV-"), number.count <= 13 else { return nil }
            return Int(number.dropFirst(4))
        }.max() ?? 0
        var sequence = max(0, maximum) + 1
        while numbers.contains(String(format: "INV-%04ld", sequence)) { sequence += 1 }
        return String(format: "INV-%04ld", sequence)
    }

    /// Walk backwards through the immutable versions. A replaced draft can be
    /// edited or issued later, so only its identity is stable across revisions.
    func validateHistory() throws {
        let all = invoices + archivedInvoices
        let numbers = reservedNumbers
        guard Set(numbers).count == numbers.count else { throw BillingError.duplicateNumber }
        guard !corrections.isEmpty else { return }
        let reversedPayouts = Set(corrections.compactMap { change -> TransactionReference? in
            if case .payout(let p) = change.original, change.replacement == nil { return p.reference }
            return nil
        })
        guard reversedPayments.isDisjoint(with: receipts.map(\.reference)),
              reversedPayouts.isDisjoint(with: payouts.map(\.reference)) else { throw BillingError.reversedReference }
        guard Set(all.map(\.id)).count == all.count,
              Set(corrections.map(\.id)).count == corrections.count else { throw BillingError.invalidCorrection }
        var known = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var payments = Dictionary(uniqueKeysWithValues: receipts.map { ($0.reference, $0) })
        var deposits = Dictionary(uniqueKeysWithValues: payouts.map { ($0.reference, $0) })
        var costs = Dictionary(uniqueKeysWithValues: expenses.map { ($0.id, $0) })
        var terms = Dictionary(uniqueKeysWithValues: retainers.map { ($0.id, $0) })
        var voided = Set(archivedInvoices.map(\.id))
        for change in corrections.reversed() {
            guard !change.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  change.date.timeIntervalSinceReferenceDate.isFinite else { throw BillingError.missingReason }
            try change.original.validate(replacement: change.replacement)
            switch change.original {
            case .invoice(let invoice):
                if case .invoice(let copy) = change.replacement {
                    guard let current = known.removeValue(forKey: copy.id), current.projectID == copy.projectID,
                          current.companyID == copy.companyID, !voided.contains(copy.id) else {
                        throw BillingError.invalidCorrection
                    }
                }
                voided.remove(invoice.id)
            case .receipt(let receipt):
                guard let invoice = known[receipt.invoiceID],
                      !voided.contains(invoice.id), !invoice.isDraft, receipt.receivedAt >= invoice.issued,
                      receipt.gross.currency == invoice.total.currency,
                      receipt.gross.amount <= invoice.historicalLimit(on: receipt.receivedAt),
                      payments[receipt.reference].map(LedgerEntry.receipt) == change.replacement else {
                    throw BillingError.invalidCorrection
                }
                payments[receipt.reference] = receipt
            case .payout(let payout):
                guard deposits[payout.reference].map(LedgerEntry.payout) == change.replacement else {
                    throw BillingError.invalidCorrection
                }
                try ReconciledLedger.validate(payout, against: payments)
                deposits[payout.reference] = payout
            case .expense(let expense):
                guard costs[expense.id].map(LedgerEntry.expense) == change.replacement else {
                    throw BillingError.invalidCorrection
                }
                costs[expense.id] = expense
            case .retainer(let retainer):
                guard terms[retainer.id].map(LedgerEntry.retainer) == change.replacement else {
                    throw BillingError.invalidCorrection
                }
                terms[retainer.id] = retainer
            }
        }
    }
}

public extension InvoiceWorkspace {
    /// A single validated snapshot write changes reports and archives the previous record.
    mutating func correct(_ original: LedgerEntry, replacingWith replacement: LedgerEntry?, reason: String,
                          attachment: ExpenseReceipt? = nil) throws {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw BillingError.missingReason }
        try original.validate(replacement: replacement)
        var invoices = snapshot.invoices, receipts = snapshot.receipts, payouts = snapshot.payouts
        var expenses = snapshot.expenses, retainers = snapshot.retainers
        func replace<T: Equatable>(_ value: T, in items: inout [T], with new: T?) throws {
            guard let index = items.firstIndex(of: value) else { throw BillingError.invalidCorrection }
            if let new { items[index] = new } else { items.remove(at: index) }
        }
        switch original {
        case .invoice(let invoice):
            guard !receipts.contains(where: { $0.invoiceID == invoice.id }) else { throw BillingError.paymentAttached }
            guard invoice.gstNotes.isEmpty else { throw GSTError.adjustment }
            try replace(invoice, in: &invoices, with: nil)
            if case .invoice(let copy) = replacement { invoices.append(copy) }
        case .receipt(let receipt):
            guard !payouts.contains(where: { $0.receiptReferences.contains(receipt.reference) }) else {
                throw BillingError.settledPayment
            }
            let update: ClientReceipt? = if case .receipt(let value) = replacement { value } else { nil }
            try replace(receipt, in: &receipts, with: update)
        case .payout(let payout):
            let update: BankPayout? = if case .payout(let value) = replacement { value } else { nil }
            try replace(payout, in: &payouts, with: update)
        case .expense(let expense):
            let update: Expense? = if case .expense(let value) = replacement { value } else { nil }
            if let update, expense.schedule != update.schedule, !snapshot.latestRecurringExpenses.contains(expense) {
                throw ExpenseError.staleOccurrence
            }
            try replace(expense, in: &expenses, with: update)
        case .retainer(let retainer):
            let update: Retainer? = if case .retainer(let value) = replacement { value } else { nil }
            try replace(retainer, in: &retainers, with: update)
        }
        let change = Correction(id: UUID(), original: original, replacement: replacement, reason: reason, date: .now)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: invoices, receipts: receipts,
                 expenses: expenses, retainers: retainers, payouts: payouts, corrections: snapshot.corrections + [change], attachment: attachment)
    }
}
