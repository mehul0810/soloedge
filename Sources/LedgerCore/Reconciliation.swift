import Foundation

public enum ReconciliationError: Error, Equatable {
    case invalidReference, conflictingReference, invalidFee, invalidPayout, alreadySettled, invalidRetainer
}

public struct PaymentSource: Hashable, Sendable, Codable {
    public let platform: String
    public let account: String
    public let kind: Kind

    public enum Kind: String, Hashable, Sendable, Codable { case directBank, intermediary }

    public init(platform: String, account: String, kind: Kind) throws {
        guard !platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ReconciliationError.invalidReference }
        (self.platform, self.account, self.kind) = (platform, account, kind)
    }
}

public struct TransactionReference: Hashable, Sendable, Codable {
    public let source: PaymentSource
    public let externalID: String

    public init(source: PaymentSource, externalID: String) throws {
        let normalized = externalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw ReconciliationError.invalidReference }
        (self.source, self.externalID) = (source, normalized)
    }
}

public struct ClientReceipt: Equatable, Sendable, Codable {
    public let reference: TransactionReference
    public let invoiceID: UUID
    public let gross: Money
    public let fee: Money?
    public let receivedAt: Date
    public var net: Decimal { gross.amount - (fee?.amount ?? 0) }

    public init(reference: TransactionReference, invoiceID: UUID, gross: Money,
                fee: Money? = nil, receivedAt: Date) throws {
        if let fee {
            guard fee.currency == gross.currency, fee.amount <= gross.amount
            else { throw ReconciliationError.invalidFee }
            _ = try gross.amount.subtractingExactly(fee.amount)
        }
        (self.reference, self.invoiceID, self.gross, self.fee, self.receivedAt)
            = (reference, invoiceID, gross, fee, receivedAt)
    }
}

public struct BankPayout: Equatable, Sendable, Codable {
    public let reference: TransactionReference
    public let receiptReferences: Set<TransactionReference>
    public let bankAmount: Money
    public let depositedAt: Date

    public init(reference: TransactionReference, receiptReferences: Set<TransactionReference>,
                bankAmount: Money, depositedAt: Date) {
        (self.reference, self.receiptReferences, self.bankAmount, self.depositedAt)
            = (reference, receiptReferences, bankAmount, depositedAt)
    }
}

public struct Retainer: Sendable, Codable, Equatable {
    public let id: UUID
    public let projectID: UUID?
    public let amountPerTerm: Money
    public let monthsPerTerm: Int
    public let startsAt: Date
    public let endsAt: Date?

    public init(id: UUID, amountPerTerm: Money, monthsPerTerm: Int,
                startsAt: Date, endsAt: Date? = nil, projectID: UUID? = nil) throws {
        guard monthsPerTerm > 0, endsAt.map({ $0 > startsAt }) ?? true
        else { throw ReconciliationError.invalidRetainer }
        (self.id, self.projectID, self.amountPerTerm, self.monthsPerTerm, self.startsAt, self.endsAt)
            = (id, projectID, amountPerTerm, monthsPerTerm, startsAt, endsAt)
    }
}

public enum ReportPeriod: Hashable, Sendable {
    case month, quarter, year

    /// Fiscal years are named by the calendar year they begin in. A January fiscal year is calendar-year reporting.
    public func interval(containing instant: Date, in timeZone: TimeZone,
                         fiscalYearStartMonth: Int = 4) throws -> DateInterval {
        guard (1...12).contains(fiscalYearStartMonth) else { throw LedgerError.invalidDates }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let month = calendar.dateInterval(of: .month, for: instant)?.start
        else { throw LedgerError.invalidDates }
        let monthNumber = calendar.component(.month, from: month)
        let fiscalOffset = (monthNumber - fiscalYearStartMonth + 12) % 12
        let shift: Int, length: Int
        switch self {
        case .month: (shift, length) = (0, 1)
        case .quarter: (shift, length) = (fiscalOffset % 3, 3)
        case .year: (shift, length) = (fiscalOffset, 12)
        }
        let start = try AccountingCalendar.monthStart(-shift, from: month, in: calendar)
        let end = try AccountingCalendar.monthStart(length, from: start, in: calendar)
        return DateInterval(start: start, end: end)
    }
}

public struct CashActivity: Equatable, Sendable {
    public let bankDeposits: Decimal
    public let expenses: Decimal
    public var net: Decimal { bankDeposits - expenses }
}

public struct BusinessReport: Sendable {
    public let invoiceTotals: [String: Totals]
    public let fees: [String: Decimal]
    public let bankDeposits: [String: Decimal]
    public let pendingPayouts: [String: Decimal]
    public let closingMRR: [String: Decimal]

    /// All reported currencies, including a currency used only for cash or MRR.
    public var currencies: [String] {
        Set(invoiceTotals.keys).union(bankDeposits.keys).union(closingMRR.keys).sorted()
    }

    /// Cash movement by currency: bank deposits less recorded expenses. Unsettled
    /// processor receipts and billed invoices are not deposits. Processor fees
    /// already withheld from deposits are not deducted again.
    public var cashActivity: [String: CashActivity] {
        var rows = bankDeposits.mapValues { CashActivity(bankDeposits: $0, expenses: 0) }
        for (currency, totals) in invoiceTotals where totals.spent != 0 {
            rows[currency] = CashActivity(bankDeposits: bankDeposits[currency, default: 0], expenses: totals.spent)
        }
        return rows
    }
}

/// An immutable calculation slice. Inputs use synthetic/manual transaction references, not provider APIs.
public struct ReconciledLedger: Sendable {
    private let ledger: Ledger
    private let receipts: [ClientReceipt]
    private let payouts: [BankPayout]
    private let settlementDates: [TransactionReference: Date]
    private let retainers: [Retainer]

    public init(invoices: [Invoice], receipts: [ClientReceipt], payouts: [BankPayout],
                expenses: [Expense] = [], retainers: [Retainer] = []) throws {
        let (orderedReceipts, receiptIndex) = try Self.indexing(receipts, by: \.reference)
        let (orderedPayouts, _) = try Self.indexing(payouts, by: \.reference)
        let ledger = try Ledger(invoices: invoices, payments: orderedReceipts.map {
            Payment(invoiceID: $0.invoiceID, money: $0.gross, date: $0.receivedAt)
        }, expenses: expenses)
        guard Set(retainers.map(\.id)).count == retainers.count else {
            throw ReconciliationError.invalidRetainer
        }

        var settlementDates: [TransactionReference: Date] = [:]
        for payout in orderedPayouts {
            try Self.validate(payout, against: receiptIndex)
            for reference in payout.receiptReferences {
                guard settlementDates.updateValue(payout.depositedAt, forKey: reference) == nil
                else { throw ReconciliationError.alreadySettled }
            }
        }
        (self.ledger, self.receipts, self.payouts, self.settlementDates, self.retainers)
            = (ledger, orderedReceipts, orderedPayouts, settlementDates, retainers)
    }

    static func validate(_ payout: BankPayout, against receiptIndex: [TransactionReference: ClientReceipt]) throws {
        guard payout.reference.source.kind == .intermediary, !payout.receiptReferences.isEmpty
        else { throw ReconciliationError.invalidPayout }
        var sourceCurrencies: Set<String> = []
        var net = Decimal.zero
        // Checked addition can fail on intermediate sums. Sets have no
        // insertion order, so always validate in a stable reference order.
        let references = payout.receiptReferences.sorted {
            ($0.source.platform, $0.source.account, $0.source.kind.rawValue, $0.externalID) <
                ($1.source.platform, $1.source.account, $1.source.kind.rawValue, $1.externalID)
        }
        for reference in references {
            guard let receipt = receiptIndex[reference], reference.source == payout.reference.source,
                  receipt.receivedAt <= payout.depositedAt
            else { throw ReconciliationError.invalidPayout }
            sourceCurrencies.insert(receipt.gross.currency)
            try net.accumulate(receipt.net)
        }
        guard sourceCurrencies.count == 1, net > 0,
              !sourceCurrencies.contains(payout.bankAmount.currency) || net == payout.bankAmount.amount
        else { throw ReconciliationError.invalidPayout }
    }

    /// Only positive proceeds require a deposit. Fully withheld receipts still count toward gross and fees.
    /// This is a matching queue, not the pending balance for a historical period.
    public var unsettledReceipts: [ClientReceipt] {
        receipts.filter {
            $0.reference.source.kind == .intermediary && $0.net > 0 && settlementDates[$0.reference] == nil
        }.sorted {
            let lhs = $0.reference, rhs = $1.reference
            return ($0.receivedAt, lhs.source.platform, lhs.source.account, lhs.externalID) <
                ($1.receivedAt, rhs.source.platform, rhs.source.account, rhs.externalID)
        }
    }

    public func report(_ interval: DateInterval) throws -> BusinessReport {
        let outstanding = try ledger.report(from: interval.start, to: interval.end)
        var fees: [String: Decimal] = [:], deposits: [String: Decimal] = [:]
        var pending: [String: Decimal] = [:], recurring: [String: Decimal] = [:]
        func inside(_ date: Date) -> Bool { date >= interval.start && date < interval.end }
        for receipt in receipts where receipt.receivedAt < interval.end {
            let currency = receipt.gross.currency
            if inside(receipt.receivedAt), let fee = receipt.fee {
                try fees[currency, default: 0].accumulate(fee.amount)
            }
            if receipt.reference.source.kind == .directBank {
                if inside(receipt.receivedAt) { try deposits[currency, default: 0].accumulate(receipt.net) }
            } else if receipt.net > 0, settlementDates[receipt.reference].map({ $0 >= interval.end }) ?? true {
                try pending[currency, default: 0].accumulate(receipt.net)
            }
        }
        for payout in payouts where inside(payout.depositedAt) {
            try deposits[payout.bankAmount.currency, default: 0].accumulate(payout.bankAmount.amount)
        }
        // Closing MRR is a snapshot immediately before the half-open period ends, never a sum of months.
        for retainer in retainers where retainer.startsAt < interval.end
            && (retainer.endsAt.map { $0 >= interval.end } ?? true) {
            recurring[retainer.amountPerTerm.currency, default: 0]
                += retainer.amountPerTerm.amount / Decimal(retainer.monthsPerTerm)
        }
        // Monthly rates may repeat (e.g. 100 / 3). Preserve the existing decimal
        // rate precision while rejecting overflow, unlike exact cash movements.
        guard !recurring.values.contains(where: { $0.isNaN }) else { throw LedgerError.invalidMoney }
        for (currency, totals) in outstanding {
            _ = try deposits[currency, default: 0].subtractingExactly(totals.spent)
        }
        return BusinessReport(invoiceTotals: outstanding, fees: fees, bankDeposits: deposits,
                              pendingPayouts: pending, closingMRR: recurring)
    }

    /// Exact duplicate input is safe to replay. Conflicting rows require correction, not silent overwrite.
    private static func indexing<Value: Equatable>(
        _ values: [Value], by key: KeyPath<Value, TransactionReference>
    ) throws -> ([Value], [TransactionReference: Value]) {
        // Use input order for all sums, never the randomized dictionary order.
        var ordered: [Value] = []
        var index: [TransactionReference: Value] = [:]
        for value in values {
            let reference = value[keyPath: key]
            if let existing = index[reference] {
                guard existing == value else { throw ReconciliationError.conflictingReference }
                continue
            }
            ordered.append(value)
            index[reference] = value
        }
        return (ordered, index)
    }
}
