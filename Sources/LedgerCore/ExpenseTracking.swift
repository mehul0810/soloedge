import CoreGraphics
import Foundation
import ImageIO

public enum ExpenseCategory: String, Codable, CaseIterable, Sendable {
    case software = "Software", hosting = "Hosting", equipment = "Equipment", office = "Office"
    case contractors = "Contractors", travel = "Travel", marketing = "Marketing"
    case services = "Professional services", other = "Other"
}

public enum ExpenseCadence: Int, Codable, CaseIterable, Sendable {
    case monthly = 1, quarterly = 3, yearly = 12
}

public enum ExpenseError: Error, Equatable {
    case invalidTax, invalidReceipt, receiptTooLarge, invalidSchedule, staleOccurrence
}

/// An occurrence is a suggestion until explicitly recorded. Always count from
/// the first date so February never shifts a January 31 series into March 28.
public struct ExpenseSchedule: Codable, Equatable, Sendable {
    public let series: UUID
    public let anchor: Date
    public let cadence: ExpenseCadence
    public let index: Int
    public var stopped: Bool

    public init(anchor: Date, cadence: ExpenseCadence) {
        series = UUID()
        self.anchor = anchor
        self.cadence = cadence
        index = 0
        stopped = false
    }

    private init(after previous: Self) {
        series = previous.series
        anchor = previous.anchor
        cadence = previous.cadence
        index = previous.index + 1
        stopped = false
    }

    public func nextDate(in calendar: Calendar) -> Date? {
        guard !stopped, (0..<120000).contains(index) else { return nil }
        return calendar.date(byAdding: .month, value: (index + 1) * cadence.rawValue, to: anchor)
    }

    fileprivate func next() throws -> Self {
        guard !stopped, (0..<120000).contains(index) else { throw ExpenseError.invalidSchedule }
        return Self(after: self)
    }
}

/// Payloads are stored once even when the expense appears in several corrections.
public struct ExpenseReceipt: Codable, Identifiable, Sendable, Equatable {
    public static let limit = 4 * 1024 * 1024
    public let id: UUID
    public let name: String
    public let data: Data

    public init(id: UUID = UUID(), name: String, data: Data) throws {
        guard data.count <= Self.limit else { throw ExpenseError.receiptTooLarge }
        guard !name.isEmpty, name.utf8.count <= 255, !name.contains("/"), !name.contains(":"),
              !name.contains("\\"), name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ExpenseError.invalidReceipt
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "pdf" {
            guard data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData),
                  let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else { throw ExpenseError.invalidReceipt }
        } else {
            guard ["png", "jpg", "jpeg"].contains(ext),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == (ext == "png" ? "public.png" : "public.jpeg"),
                  CGImageSourceGetCount(source) > 0,
                  CGImageSourceGetStatus(source) == .statusComplete else { throw ExpenseError.invalidReceipt }
        }
        self.id = id
        self.name = name
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id), name: values.decode(String.self, forKey: .name),
                      data: values.decode(Data.self, forKey: .data))
    }
}

extension Expense {
    public var categoryName: String { category?.rawValue ?? "Uncategorized" }
    var hasTracking: Bool { includedGST != nil || category != nil || schedule != nil || receiptID != nil }
}

extension LedgerSnapshot {
    private var historicalExpenses: [Expense] {
        corrections.compactMap { if case .expense(let old) = $0.original { old } else { nil } }
    }

    public var requiresExpenseFormat8: Bool {
        func attributed(_ item: Expense) -> Bool { item.vendor != nil || item.projectID != nil }
        return expenses.contains(where: attributed) || corrections.contains { change in
            if case .expense(let old) = change.original, attributed(old) { return true }
            if case .expense(let new) = change.replacement, attributed(new) { return true }
            return false
        }
    }

    public func suggestedCategory(vendor: String) -> ExpenseCategory? {
        let name = vendor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return expenses.last { item in
            item.category != nil && item.vendor?.caseInsensitiveCompare(name) == .orderedSame
        }?.category
    }

    public var requiresExpenseFormat: Bool {
        expenses.contains(where: \.hasTracking) || historicalExpenses.contains(where: \.hasTracking)
    }

    func validateExpenses() throws {
        let all = expenses + historicalExpenses
        let projectIDs = Set(projects.map(\.id))
        for item in all {
            if let project = item.projectID, !projectIDs.contains(project) { throw InvoiceWorkspaceError.invalidProject }
            if let tax = item.includedGST {
                var value = tax.amount, rounded = Decimal()
                NSDecimalRound(&rounded, &value, 2, .plain)
                guard tax.currency == "INR", item.money.currency == "INR", value == rounded,
                      value < item.money.amount else { throw ExpenseError.invalidTax }
            }
        }
        let ids = Set(expenseReceipts.map(\.id))
        guard ids.count == expenseReceipts.count, ids == Set(all.compactMap(\.receiptID)) else {
            throw ExpenseError.invalidReceipt
        }
        var series: [UUID: ExpenseSchedule] = [:]
        var recorded: [UUID: Set<Int>] = [:]
        for item in all.compactMap(\.schedule) {
            guard (0...120000).contains(item.index), item.anchor.timeIntervalSinceReferenceDate.isFinite else {
                throw ExpenseError.invalidSchedule
            }
            if let first = series[item.series], first.cadence != item.cadence || first.anchor != item.anchor {
                throw ExpenseError.invalidSchedule
            }
            series[item.series] = item
            recorded[item.series, default: []].insert(item.index)
        }
        for indices in recorded.values {
            guard indices.max() == indices.count - 1 else { throw ExpenseError.invalidSchedule }
        }
        var positions: [UUID: Set<Int>] = [:]
        for item in expenses.compactMap(\.schedule) {
            guard positions[item.series, default: []].insert(item.index).inserted else {
                throw ExpenseError.invalidSchedule
            }
        }
    }

    public var latestRecurringExpenses: [Expense] {
        var latest: [UUID: Expense] = [:]
        for expense in expenses {
            guard let item = expense.schedule, item.index > (latest[item.series]?.schedule?.index ?? -1) else { continue }
            latest[item.series] = expense
        }
        return Array(latest.values)
    }

    public func categoryTotals(for entries: [Expense]) throws -> [String: [String: Decimal]] {
        var totals: [String: [String: Decimal]] = [:]
        for expense in entries {
            try totals[expense.money.currency, default: [:]][expense.categoryName, default: 0].accumulate(expense.money.amount)
        }
        return totals
    }
}

public extension InvoiceWorkspace {
    @discardableResult
    mutating func recordExpense(amount: String, currency: String, date: Date, memo: String,
                                category: ExpenseCategory?, cadence: ExpenseCadence?,
                                receipt: ExpenseReceipt?, repeating previous: Expense? = nil, includedGST: Money? = nil,
                                vendor: String? = nil, projectID: UUID? = nil) throws -> Expense {
        let schedule: ExpenseSchedule?
        if let previous {
            guard snapshot.latestRecurringExpenses.contains(previous), let plan = previous.schedule,
                  plan.cadence == cadence else { throw ExpenseError.staleOccurrence }
            schedule = try plan.next()
        } else {
            schedule = cadence.map { ExpenseSchedule(anchor: date, cadence: $0) }
        }
        let text = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        let expense = try Expense(money: Money(exactText: amount, currency: currency), date: date,
                                  memo: text.isEmpty ? nil : text, category: category,
                                  schedule: schedule, receiptID: receipt?.id, includedGST: includedGST,
                                  vendor: vendor, projectID: projectID)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                 expenses: snapshot.expenses + [expense], attachment: receipt)
        return expense
    }
}
