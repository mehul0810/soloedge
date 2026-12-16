import Foundation

public struct GSTNote: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case credit = "Credit note", debit = "Debit note"
    }

    public let kind: Kind
    public let number: String
    public let date: Date
    public let issuanceZone: String
    public let reason: String
    public let subtotal: Money
    public var id: String { number }
    public var sign: Decimal { kind == .credit ? -1 : 1 }

    public init(kind: Kind, number: String, date: Date, reason: String, subtotal: Money, timeZone: TimeZone = .current) {
        self.kind = kind
        self.number = number.trimmingCharacters(in: .whitespacesAndNewlines)
        self.date = date
        self.issuanceZone = timeZone.identifier
        self.reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subtotal = subtotal
    }
}

extension Invoice {
    public var gstNotes: [GSTNote] { details?.notes ?? [] }
    public var adjustedAmount: Decimal { adjustedAmount(before: nil) }

    // The constructor validates every note and component. No note changes the
    // original invoice PDF, and each has its own effective reporting date.
    func adjustments(before end: Date?) -> [(date: Date, delta: Decimal)] {
        guard let gst = details?.gst else { return [] }
        return gstNotes.compactMap { note in
            if let end, note.date >= end { return nil }
            guard let amounts = try? gst.calculate(note.subtotal) else { return nil }
            return (note.date, note.sign * amounts.gross)
        }
    }

    public func adjustedAmount(before end: Date?) -> Decimal {
        adjustments(before: end).reduce(total.amount) { $0 + $1.delta }
    }

    // A subsequently issued credit can be backdated. A reversed receipt only
    // needs to fit a balance that was possible before a later adjustment.
    func historicalLimit(on date: Date) -> Decimal {
        var amount = total.amount, limit = amount
        for event in adjustments(before: nil) where event.date <= date {
            amount += event.delta
            limit = max(limit, amount)
        }
        return limit
    }

    static func validateGST(_ details: InvoiceDetails, lines: [InvoiceLine], total: Money,
                            issued: Date, number: String?) throws {
        guard let gst = details.gst else {
            guard details.notes == nil else { throw GSTError.adjustment }
            return
        }
        guard try gst.validate(billTo: details.billTo, lines: lines) == total else { throw InvoiceLineError.totalMismatch }
        if let number, !GST.serial(number) { throw GSTError.number }
        guard let notes = details.notes else { return }
        guard number != nil else { throw GSTError.adjustment }
        let amounts = try gst.calculate(InvoiceLine.total(for: lines))
        var value = amounts.value, tax = amounts.tax
        var last = issued
        for note in notes {
            guard GST.serial(note.number) else { throw GSTError.number }
            guard TimeZone(identifier: note.issuanceZone) != nil, note.date >= last, note.date.timeIntervalSinceReferenceDate.isFinite,
                  note.subtotal.currency == total.currency,
                  !note.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GSTError.adjustment
            }
            last = note.date
            let adjustment = try gst.calculate(note.subtotal)
            value = try value.addingExactly(note.sign * adjustment.value)
            tax = try tax.addingExactly(note.sign * adjustment.tax)
            guard value >= 0, tax >= 0, value > 0 || tax == 0 else { throw GSTError.adjustment }
        }
    }
}

extension GST {
    static func serial(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9\/-]{0,15}/) != nil
    }
}

extension InvoiceWorkspace {
    public mutating func addGSTNote(invoiceID: UUID, note: GSTNote) throws {
        var invoices = snapshot.invoices
        guard let i = invoices.firstIndex(where: { $0.id == invoiceID }),
              let details = invoices[i].details, let gst = details.gst,
              note.date <= Date.now else { throw GSTError.adjustment }
        let invoice = invoices[i]
        let updated = InvoiceDetails(seller: details.seller, billTo: details.billTo,
                                     terms: details.terms, note: details.note, gst: gst, notes: invoice.gstNotes + [note], logo: details.logo, template: details.template)
        invoices[i] = try Invoice(id: invoiceID, companyID: invoice.companyID, projectID: invoice.projectID,
                                  total: invoice.total, issued: invoice.issued, due: invoice.due,
                                  lines: invoice.lines, details: updated, number: invoice.number,
                                  issuanceZone: invoice.issuanceZone, billingCycle: invoice.billingCycle)
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: invoices)
    }
}
