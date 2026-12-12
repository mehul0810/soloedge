import Foundation

public enum LedgerError: Error, Equatable {
    case invalidCurrency, invalidMoney, invalidDates, duplicateInvoice, invalidPayment
}

public struct Money: Equatable, Sendable, Codable {
    public let amount: Decimal
    public let currency: String

    public init(_ amount: Decimal, _ currency: String) throws {
        guard Locale.Currency.isoCurrencies.contains(where: { $0.identifier == currency })
        else { throw LedgerError.invalidCurrency }
        guard !amount.isNaN && amount > 0 else { throw LedgerError.invalidMoney }
        self.amount = amount
        self.currency = currency
    }
}

public struct Invoice: Sendable, Codable {
    public let id: UUID
    public let companyID: UUID
    public let projectID: UUID
    public let total: Money
    public let issued: Date
    public let due: Date
    public let isDraft: Bool
    private let storedLines: [InvoiceLine]?
    public var lines: [InvoiceLine] { storedLines ?? [] }

    public init(id: UUID, companyID: UUID, projectID: UUID, total: Money,
                issued: Date, due: Date, isDraft: Bool = false, lines: [InvoiceLine] = []) throws {
        guard due >= issued else { throw LedgerError.invalidDates }
        if !lines.isEmpty {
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

public struct Expense: Sendable, Codable {
    public let id: UUID
    public let money: Money
    public let date: Date
    public let memo: String?
    public init(id: UUID = UUID(), money: Money, date: Date, memo: String? = nil) {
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
    private let invoices: [UUID: Invoice]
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
                  }),
                  group.reduce(Decimal.zero, { $0 + $1.money.amount }) <= invoice.total.amount
            else { throw LedgerError.invalidPayment }
        }
        (self.invoices, self.payments, self.expenses) = (index, groups, expenses)
    }

    /// Flows cover a half-open period; balances are measured at the end of that period.
    /// The caller supplies date boundaries aligned to its accounting time zone.
    public func report(from start: Date, to exclusiveEnd: Date) throws -> [String: Totals] {
        guard start < exclusiveEnd else { throw LedgerError.invalidDates }
        var rows: [String: Totals] = [:]
        for invoice in invoices.values where !invoice.isDraft && invoice.issued < exclusiveEnd {
            let currency = invoice.total.currency
            var row = rows[currency, default: Totals()]
            if invoice.issued >= start { row.invoiced += invoice.total.amount }
            var paidBeforeEnd: Decimal = 0
            for payment in payments[invoice.id, default: []] where payment.date < exclusiveEnd {
                paidBeforeEnd += payment.money.amount
                if payment.date >= start { row.received += payment.money.amount }
            }
            let balance = invoice.total.amount - paidBeforeEnd
            row.outstanding += balance
            if invoice.due < exclusiveEnd { row.overdue += balance }
            rows[currency] = row
        }
        for expense in expenses where expense.date >= start && expense.date < exclusiveEnd {
            rows[expense.money.currency, default: Totals()].spent += expense.money.amount
        }
        return rows
    }

    public func invoices(companyID: UUID, projectID: UUID) -> [Invoice] {
        invoices.values.filter { $0.companyID == companyID && $0.projectID == projectID }
            .sorted { ($0.issued, $0.id.uuidString) < ($1.issued, $1.id.uuidString) }
    }
}
