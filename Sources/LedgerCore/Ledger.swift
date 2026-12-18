import Foundation

public enum LedgerError: Error, Equatable {
    case invalidCurrency, invalidMoney, invalidDates, duplicateInvoice, invalidPayment
}

// Decimal operators discard calculation errors, including a lost cent when
// exponents differ widely. Never authorize a payment or publish a rounded sum.
extension Decimal {
    func addingExactly(_ other: Decimal) throws -> Decimal {
        var lhs = self, rhs = other, result = Decimal.zero
        // Even .noError can hide truncation when the mantissa needs another
        // digit. Verify both operands survive the round trip in either order.
        guard NSDecimalAdd(&result, &lhs, &rhs, .plain) == .noError, !result.isNaN,
              result - self == other, result - other == self else {
            throw LedgerError.invalidMoney
        }
        return result
    }

    func subtractingExactly(_ other: Decimal) throws -> Decimal {
        try addingExactly(-other)
    }

    mutating func accumulate(_ amount: Decimal) throws {
        self = try addingExactly(amount)
    }
}

public struct Money: Equatable, Sendable, Codable {
    private static let currencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))
    public let amount: Decimal
    public let currency: String

    public init(_ amount: Decimal, _ currency: String) throws {
        guard Self.currencyCodes.contains(currency)
        else { throw LedgerError.invalidCurrency }
        guard !amount.isNaN && amount > 0 else { throw LedgerError.invalidMoney }
        self.amount = amount
        self.currency = currency
    }
}

public struct Invoice: Sendable, Codable, Equatable {
    public let id: UUID
    public let companyID: UUID
    public let projectID: UUID
    public let total: Money
    public let issued: Date
    public let due: Date
    public let isDraft: Bool
    public let details: InvoiceDetails?
    public let number: String?
    public let issuanceZone: String?
    public let billingCycle: BillingCycle?
    private let storedLines: [InvoiceLine]?
    public var lines: [InvoiceLine] { storedLines ?? [] }

    public init(id: UUID, companyID: UUID, projectID: UUID, total: Money,
                issued: Date, due: Date, isDraft: Bool = false, lines: [InvoiceLine] = [],
                details: InvoiceDetails? = nil, number: String? = nil, issuanceZone: String? = nil,
                billingCycle: BillingCycle? = nil) throws {
        try billingCycle?.validate()
        self.billingCycle = billingCycle
        if let logo = details?.logo { _ = try InvoiceLogo.image(logo) }
        if let issuanceZone {
            guard number != nil, TimeZone(identifier: issuanceZone) != nil else { throw LedgerError.invalidDates }
        }
        self.issuanceZone = issuanceZone
        if let number {
            guard !isDraft, InvoiceDetails.validNumber(number) else { throw BillingError.invalidNumber }
            guard details?.isComplete == true else { throw BillingError.incompleteInvoice }
        } else if !isDraft && details != nil {
            throw BillingError.invalidNumber
        }
        self.details = details
        self.number = number
        guard due >= issued else { throw LedgerError.invalidDates }
        if let details, details.gst != nil || details.notes != nil {
            try Self.validateGST(details, lines: lines, total: total, issued: issued, number: number)
        } else if !lines.isEmpty {
            let lineTotal = try InvoiceLine.total(for: lines)
            guard lineTotal.currency == total.currency else { throw InvoiceLineError.currencyMismatch }
            guard lineTotal == total else { throw InvoiceLineError.totalMismatch }
        }
        storedLines = lines.isEmpty ? nil : lines
        (self.id, self.companyID, self.projectID, self.total, self.issued, self.due, self.isDraft)
            = (id, companyID, projectID, total, issued, due, isDraft)
    }
}

public struct Payment: Sendable {
    public let invoiceID: UUID
    public let money: Money
    public let date: Date
    public init(invoiceID: UUID, money: Money, date: Date) {
        (self.invoiceID, self.money, self.date) = (invoiceID, money, date)
    }
}

public struct Expense: Sendable, Codable, Equatable {
    public let id: UUID
    public let money: Money
    public let date: Date
    public let memo: String?
    public let category: ExpenseCategory?
    public let schedule: ExpenseSchedule?
    public let receiptID: UUID?
    public let vendor: String?
    public let projectID: UUID?
    public let includedGST: Money?

    public init(id: UUID = UUID(), money: Money, date: Date, memo: String? = nil,
                category: ExpenseCategory? = nil, schedule: ExpenseSchedule? = nil, receiptID: UUID? = nil,
                includedGST: Money? = nil, vendor: String? = nil, projectID: UUID? = nil) {
        let name = vendor?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.vendor = name == "" ? nil : name
        self.projectID = projectID
        self.includedGST = includedGST
        self.category = category
        self.schedule = schedule
        self.receiptID = receiptID
        (self.id, self.money, self.date, self.memo) = (id, money, date, memo)
    }
}

public struct Totals: Equatable, Sendable {
    public fileprivate(set) var invoiced: Decimal = 0
    public fileprivate(set) var received: Decimal = 0
    public fileprivate(set) var spent: Decimal = 0
    public fileprivate(set) var outstanding: Decimal = 0
    public fileprivate(set) var overdue: Decimal = 0
    public var netCash: Decimal { received - spent }
}

public struct Ledger: Sendable {
    private let invoices: [Invoice]
    private let payments: [UUID: [Payment]]
    private let expenses: [Expense]

    public init(invoices: [Invoice], payments: [Payment], expenses: [Expense]) throws {
        var index: [UUID: Invoice] = [:]
        for invoice in invoices {
            guard index.updateValue(invoice, forKey: invoice.id) == nil else {
                throw LedgerError.duplicateInvoice
            }
        }
        let groups = Dictionary(grouping: payments, by: \.invoiceID)
        for (id, group) in groups {
            guard let invoice = index[id], !invoice.isDraft,
                  group.allSatisfy({
                      $0.money.currency == invoice.total.currency && $0.date >= invoice.issued
                  })
            else { throw LedgerError.invalidPayment }
            let paid = try group.reduce(Decimal.zero) { try $0.addingExactly($1.money.amount) }
            guard paid <= invoice.adjustedAmount else { throw LedgerError.invalidPayment }
            _ = try invoice.adjustedAmount.subtractingExactly(paid)
            if !invoice.gstNotes.isEmpty {
                // A later debit cannot legitimize a payment made before that debit.
                var events = invoice.adjustments(before: nil)
                events += group.map { (date: $0.date, delta: -$0.money.amount) }
                var remaining = invoice.total.amount
                for event in events.sorted(by: { $0.date == $1.date ? $0.delta > $1.delta : $0.date < $1.date }) {
                    try remaining.accumulate(event.delta)
                    guard remaining >= 0 else { throw LedgerError.invalidPayment }
                }
            }
        }
        (self.invoices, self.payments, self.expenses) = (invoices, groups, expenses)
    }

    /// Flows cover a half-open period; balances are measured at the end of that period.
    /// The caller supplies date boundaries aligned to its accounting time zone.
    public func report(from start: Date, to exclusiveEnd: Date) throws -> [String: Totals] {
        guard start < exclusiveEnd else { throw LedgerError.invalidDates }
        var rows: [String: Totals] = [:]
        for invoice in invoices where !invoice.isDraft && invoice.issued < exclusiveEnd {
            let currency = invoice.total.currency
            var row = rows[currency, default: Totals()]
            if invoice.issued >= start { try row.invoiced.accumulate(invoice.total.amount) }
            for adjustment in invoice.adjustments(before: exclusiveEnd) where adjustment.date >= start {
                try row.invoiced.accumulate(adjustment.delta)
            }
            var paidBeforeEnd: Decimal = 0
            for payment in payments[invoice.id, default: []] where payment.date < exclusiveEnd {
                try paidBeforeEnd.accumulate(payment.money.amount)
                if payment.date >= start { try row.received.accumulate(payment.money.amount) }
            }
            let balance = try invoice.adjustedAmount(before: exclusiveEnd).subtractingExactly(paidBeforeEnd)
            try row.outstanding.accumulate(balance)
            if invoice.due < exclusiveEnd { try row.overdue.accumulate(balance) }
            rows[currency] = row
        }
        for expense in expenses where expense.date >= start && expense.date < exclusiveEnd {
            try rows[expense.money.currency, default: Totals()].spent.accumulate(expense.money.amount)
        }
        for row in rows.values {
            _ = try row.received.subtractingExactly(row.spent)
        }
        return rows
    }

    public func invoices(companyID: UUID, projectID: UUID) -> [Invoice] {
        invoices.filter { $0.companyID == companyID && $0.projectID == projectID }
            .sorted { ($0.issued, $0.id.uuidString) < ($1.issued, $1.id.uuidString) }
    }
}
