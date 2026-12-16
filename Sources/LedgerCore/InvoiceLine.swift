import Foundation

public enum InvoiceLineError: Error, Equatable {
    case emptyDescription
    case noLines
    case currencyMismatch
    case duplicateLine
    case inexactTotal
    case totalMismatch
}

public enum InvoiceUnit: String, Codable, Sendable, CaseIterable {
    case hours, days, units

    public var singular: String { String(rawValue.dropLast()) }
}

public struct InvoiceLine: Equatable, Identifiable, Sendable, Codable {
    public let id: UUID
    public let description: String
    public let amount: Money
    public let quantity: String?
    public let unit: InvoiceUnit?
    public let unitRate: Money?

    public var calculation: String? {
        guard let quantity, let unit, let unitRate else { return nil }
        let label = quantity == "1" ? unit.singular : unit.rawValue
        return "\(quantity) \(label) × \(unitRate.currency) \(unitRate.decimalText)"
    }

    public init(id: UUID = UUID(), description: String, amount: Money) throws {
        try self.init(id: id, description: description, amount: amount, quantity: nil, unit: nil, unitRate: nil)
    }

    public init(id: UUID = UUID(), description: String, quantity: String,
                unit: InvoiceUnit, unitRate: Money) throws {
        // Reuse the exact positive decimal parser. Never round a fractional quantity or its product.
        let count = try Money(exactText: quantity, currency: unitRate.currency)
        var lhs = count.amount, rhs = unitRate.amount, product = Decimal.zero
        guard NSDecimalMultiply(&product, &lhs, &rhs, .plain) == .noError,
              !product.isNaN, product > 0,
              product / count.amount == unitRate.amount, product / unitRate.amount == count.amount else {
            throw InvoiceLineError.inexactTotal
        }
        try self.init(id: id, description: description, amount: Money(product, unitRate.currency),
                      quantity: count.decimalText, unit: unit, unitRate: unitRate)
    }

    private init(id: UUID, description: String, amount: Money, quantity: String?,
                 unit: InvoiceUnit?, unitRate: Money?) throws {
        let normalized = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw InvoiceLineError.emptyDescription }
        self.id = id
        self.description = normalized
        self.amount = amount
        self.quantity = quantity
        self.unit = unit
        self.unitRate = unitRate
    }

    private enum CodingKeys: String, CodingKey { case id, description, amount, quantity, unit, unitRate }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(UUID.self, forKey: .id)
        let description = try values.decode(String.self, forKey: .description)
        let amount = try values.decode(Money.self, forKey: .amount)
        if values.contains(.quantity) || values.contains(.unit) || values.contains(.unitRate) {
            let quantity = try values.decode(String.self, forKey: .quantity)
            try self.init(id: id, description: description, quantity: quantity,
                          unit: values.decode(InvoiceUnit.self, forKey: .unit),
                          unitRate: values.decode(Money.self, forKey: .unitRate))
            guard self.amount == amount, self.quantity == quantity else { throw InvoiceLineError.totalMismatch }
        } else {
            try self.init(id: id, description: description, amount: amount)
        }
    }

    /// Adds the exact decimal values or rejects the calculation. Foundation
    /// can otherwise silently round when exponents differ substantially.
    public static func total(for lines: [Self]) throws -> Money {
        guard let currency = lines.first?.amount.currency else { throw InvoiceLineError.noLines }
        guard Set(lines.map(\.id)).count == lines.count else { throw InvoiceLineError.duplicateLine }
        var sum = Decimal.zero
        for line in lines {
            guard line.amount.currency == currency else { throw InvoiceLineError.currencyMismatch }
            guard let next = try? sum.addingExactly(line.amount.amount) else {
                throw InvoiceLineError.inexactTotal
            }
            sum = next
        }
        return try Money(sum, currency)
    }
}
