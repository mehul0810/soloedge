import Foundation

public enum InvoiceLineError: Error, Equatable {
    case emptyDescription
    case noLines
    case currencyMismatch
    case duplicateLine
    case inexactTotal
    case totalMismatch
}

public struct InvoiceLine: Equatable, Identifiable, Sendable, Codable {
    public let id: UUID
    public let description: String
    public let amount: Money

    public init(id: UUID = UUID(), description: String, amount: Money) throws {
        let normalized = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { throw InvoiceLineError.emptyDescription }
        self.id = id
        self.description = normalized
        self.amount = amount
    }

    private enum CodingKeys: String, CodingKey { case id, description, amount }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      description: values.decode(String.self, forKey: .description),
                      amount: values.decode(Money.self, forKey: .amount))
    }

    /// Adds the exact decimal values or rejects the calculation. Foundation
    /// can otherwise silently round when exponents differ substantially.
    public static func total(for lines: [Self]) throws -> Money {
        guard let currency = lines.first?.amount.currency else { throw InvoiceLineError.noLines }
        guard Set(lines.map(\.id)).count == lines.count else { throw InvoiceLineError.duplicateLine }
        var sum = Decimal.zero
        for line in lines {
            guard line.amount.currency == currency else { throw InvoiceLineError.currencyMismatch }
            var value = line.amount.amount
            var next = Decimal.zero
            guard NSDecimalAdd(&next, &sum, &value, .plain) == .noError, !next.isNaN else {
                throw InvoiceLineError.inexactTotal
            }
            sum = next
        }
        return try Money(sum, currency)
    }
}
