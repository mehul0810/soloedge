import Foundation

public enum GSTError: Error, LocalizedError {
    case seller, buyer, place, classification, amount, rate, lines, currency, lut, adjustment, number

    public var errorDescription: String? {
        switch self {
        case .seller: "Check the supplier GSTIN and state code."
        case .buyer: "Enter the billing address and check the recipient GSTIN, if registered."
        case .place: "Enter a valid two-digit place of supply code and state, or an export destination."
        case .classification: "Enter a six-digit service accounting code starting with 99."
        case .amount: "Enter a service value with at most two decimal places."
        case .rate: "Enter a GST rate above zero through 100, with at most three decimals."
        case .lines: "Use itemized service lines for GST documents."
        case .currency: "Use INR for this tax treatment. Foreign currency is supported for LUT exports."
        case .lut: "Enter the applicable LUT reference."
        case .adjustment: "Check the adjustment date, reason and amount. Credits cannot exceed outstanding charges."
        case .number: "Use up to 16 letters, numbers, slashes or hyphens, starting with a letter or number."
        }
    }
}

public struct GSTAmounts: Sendable, Equatable {
    public let value: Decimal
    public let central: Decimal
    public let state: Decimal
    public let territory: Decimal
    public let integrated: Decimal
    public var tax: Decimal { central + state + territory + integrated }
    public var gross: Decimal { value + tax }
}

/// One service classification and one tax rate per invoice. Tax-exclusive
/// amounts use per-component, document-level half-up rounding to paise.
public struct GST: Sendable, Equatable, Codable {
    public enum Mode: String, CaseIterable, Sendable, Codable {
        case domestic = "Domestic services"
        case lut = "Export under LUT"
        case export = "Export with IGST"
        case exempt = "Exempt services"
        case reverse = "Reverse charge"
    }

    public var mode: Mode = .domestic
    public var supplier = ""
    public var recipient = ""
    public var sac = ""
    public var placeCode = ""
    public var place = ""
    public var rate = ""
    public var lut = ""

    public init() {}

    public var isExport: Bool { mode == .lut || mode == .export }
    public var hasRate: Bool { mode == .domestic || mode == .export }
    public var title: String { mode == .exempt ? "Bill of supply" : "Tax invoice" }
    public var split: Bool { mode == .domestic && placeCode == String(supplier.prefix(2)) }
    public var unionTerritory: Bool { ["04", "26", "31", "35", "38"].contains(placeCode) }
    public var treatment: String {
        if mode == .domestic { return split ? (unionTerritory ? "CGST + UTGST" : "CGST + SGST") : "IGST" }
        return mode.rawValue
    }

    private func state(_ code: String) -> Bool {
        guard code.wholeMatch(of: /[0-9]{2}/) != nil, let n = Int(code) else { return false }
        return (1...38).contains(n) && n != 25 && n != 28
    }

    func gstin(_ value: String) -> Bool {
        state(String(value.prefix(2))) && value.wholeMatch(of: /[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[A-Z0-9]/) != nil
    }

    public func validate(billTo: String, lines: [InvoiceLine]) throws -> Money {
        guard !lines.isEmpty else { throw GSTError.lines }
        guard gstin(supplier) else { throw GSTError.seller }
        guard !billTo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              recipient.isEmpty || (!isExport && gstin(recipient)) else { throw GSTError.buyer }
        guard !place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isExport ? placeCode.isEmpty : state(placeCode) else { throw GSTError.place }
        guard sac.wholeMatch(of: /99[0-9]{4}/) != nil else { throw GSTError.classification }
        guard mode != .lut || !lut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GSTError.lut }
        guard lines.allSatisfy({ $0.amount.amount == rounded($0.amount.amount) }) else { throw GSTError.amount }
        let subtotal = try InvoiceLine.total(for: lines)
        return try Money(calculate(subtotal).gross, subtotal.currency)
    }

    private func rounded(_ value: Decimal) -> Decimal {
        var input = value, output = Decimal()
        NSDecimalRound(&output, &input, 2, .plain)
        return output
    }

    public func calculate(_ subtotal: Money) throws -> GSTAmounts {
        guard subtotal.currency == "INR" || mode == .lut else { throw GSTError.currency }
        let value = subtotal.amount
        // Leaves ample exact decimal headroom for the rate and all components.
        guard value <= 999_999_999_999_999, rounded(value) == value else { throw GSTError.amount }
        var percent = Decimal.zero
        if hasRate {
            guard rate.wholeMatch(of: /[0-9]{1,3}(\.[0-9]{1,3})?/) != nil,
                  let parsed = Decimal(string: rate, locale: Locale(identifier: "en_US_POSIX")),
                  parsed > 0 && parsed <= 100 else { throw GSTError.rate }
            percent = parsed
        }
        let half = split ? rounded(value * percent / 200) : 0
        return GSTAmounts(value: value, central: half, state: unionTerritory ? 0 : half,
                          territory: unionTerritory ? half : 0, integrated: split ? 0 : rounded(value * percent / 100))
    }
}
