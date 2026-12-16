import Foundation

// Schema v1 uses decimal text rather than JSON numbers so other readers need
// not pass money through a binary floating-point representation.
extension Money {
    enum CodingKeys: String, CodingKey { case amount, currency }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let text = try values.decode(String.self, forKey: .amount)
        let locale = Locale(identifier: "en_US_POSIX")
        guard var amount = Decimal(string: text, locale: locale),
              NSDecimalString(&amount, locale) == text else {
            throw DecodingError.dataCorruptedError(forKey: .amount, in: values,
                                                   debugDescription: "Expected exact canonical decimal text.")
        }
        try self.init(amount, values.decode(String.self, forKey: .currency))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(decimalText, forKey: .amount)
        try values.encode(currency, forKey: .currency)
    }
}

extension Invoice {
    enum CodingKeys: String, CodingKey {
        case id, companyID, projectID, total, issued, due, isDraft, details, number, issuanceZone, billingCycle
        case storedLines = "lines"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      companyID: values.decode(UUID.self, forKey: .companyID),
                      projectID: values.decode(UUID.self, forKey: .projectID),
                      total: values.decode(Money.self, forKey: .total),
                      issued: values.decode(Date.self, forKey: .issued),
                      due: values.decode(Date.self, forKey: .due),
                      isDraft: values.decode(Bool.self, forKey: .isDraft),
                      lines: values.decodeIfPresent([InvoiceLine].self, forKey: .storedLines) ?? [],
                      details: values.decodeIfPresent(InvoiceDetails.self, forKey: .details),
                      number: values.decodeIfPresent(String.self, forKey: .number),
                      issuanceZone: values.decodeIfPresent(String.self, forKey: .issuanceZone),
                      billingCycle: values.decodeIfPresent(BillingCycle.self, forKey: .billingCycle))
    }
}

extension PaymentSource {
    enum CodingKeys: String, CodingKey { case platform, account, kind }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(platform: values.decode(String.self, forKey: .platform),
                      account: values.decode(String.self, forKey: .account),
                      kind: values.decode(Kind.self, forKey: .kind))
    }
}

extension TransactionReference {
    enum CodingKeys: String, CodingKey { case source, externalID }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let externalID = try values.decode(String.self, forKey: .externalID)
        try self.init(source: values.decode(PaymentSource.self, forKey: .source), externalID: externalID)
        guard self.externalID == externalID else {
            throw DecodingError.dataCorruptedError(forKey: .externalID, in: values,
                                                   debugDescription: "Expected a normalized transaction reference.")
        }
    }
}

extension ClientReceipt {
    enum CodingKeys: String, CodingKey { case reference, invoiceID, gross, fee, receivedAt }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(reference: values.decode(TransactionReference.self, forKey: .reference),
                      invoiceID: values.decode(UUID.self, forKey: .invoiceID),
                      gross: values.decode(Money.self, forKey: .gross),
                      fee: values.decodeIfPresent(Money.self, forKey: .fee),
                      receivedAt: values.decode(Date.self, forKey: .receivedAt))
    }
}

extension BankPayout {
    enum CodingKeys: String, CodingKey { case reference, receiptReferences, bankAmount, depositedAt }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let references = try values.decode([TransactionReference].self, forKey: .receiptReferences)
        let unique = Set(references)
        guard unique.count == references.count else { throw LedgerStorageError.duplicateRecord }
        try self.init(reference: values.decode(TransactionReference.self, forKey: .reference),
                      receiptReferences: unique,
                      bankAmount: values.decode(Money.self, forKey: .bankAmount),
                      depositedAt: values.decode(Date.self, forKey: .depositedAt))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(reference, forKey: .reference)
        let ordered = receiptReferences.sorted {
            ($0.source.platform, $0.source.account, $0.source.kind.rawValue, $0.externalID) <
                ($1.source.platform, $1.source.account, $1.source.kind.rawValue, $1.externalID)
        }
        try values.encode(ordered, forKey: .receiptReferences)
        try values.encode(bankAmount, forKey: .bankAmount)
        try values.encode(depositedAt, forKey: .depositedAt)
    }
}

extension Retainer {
    enum CodingKeys: String, CodingKey { case id, projectID, amountPerTerm, monthsPerTerm, startsAt, endsAt }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      amountPerTerm: values.decode(Money.self, forKey: .amountPerTerm),
                      monthsPerTerm: values.decode(Int.self, forKey: .monthsPerTerm),
                      startsAt: values.decode(Date.self, forKey: .startsAt),
                      endsAt: values.decodeIfPresent(Date.self, forKey: .endsAt),
                      projectID: values.decodeIfPresent(UUID.self, forKey: .projectID))
    }
}
